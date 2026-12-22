import Foundation
import GRDB

/// One-time code printed by `barkvisor sign-in-code`. Someone who can run that command on the
/// Device can finish setup, or sign in, from a browser on another computer.
public enum SignInCodeService {
    public static let setupTTL: TimeInterval = 60 * 60
    public static let signInTTL: TimeInterval = 10 * 60

    public struct Issued: Sendable, Equatable {
        public let code: String
        /// Addresses other computers can open, best one first. Empty when the Device has none.
        public let addresses: [String]
        public let setupFinished: Bool
        public let minutes: Int
        public let port: Int
    }

    public enum DataAccess: Sendable, Equatable {
        case ready
        case notStarted
        case needsAdministrator
    }

    /// Whether this process may write to the database the running Device uses.
    public static func dataAccess(dataDir: URL, database: URL) -> DataAccess {
        let files = FileManager.default
        if files.fileExists(atPath: database.path) {
            let writable = files.isWritableFile(atPath: database.path)
                && files.isWritableFile(atPath: dataDir.path)
            return writable ? .ready : .needsAdministrator
        }
        guard files.fileExists(atPath: dataDir.path) else { return .notStarted }
        return files.isExecutableFile(atPath: dataDir.path) ? .notStarted : .needsAdministrator
    }

    public static func issue(
        db: DatabasePool,
        port: Int,
        joinedHome: Bool,
        interfaces: [HostInterfaceInfo] = HostInfoService.listInterfaceAddresses(),
        now: Date = Date(),
    ) async throws -> Issued {
        let found = try await db.write { db in
            try (
                user: User.fetchProvisionedAdmin(db) ?? User.ensureSetupAdmin(db),
                finished: User.hasProvisionedAdmin(db)
                    && (joinedHome || LibrarySettings.hasExplicitDirectory(from: db)),
                deviceUrl: RemoteAccessSettings.load(from: db).deviceUrl,
                secureUrl: RemoteAccessSettings.loadSecureUrl(from: db),
            )
        }
        let hosts = PairingAddresses.advertisedIPv4(
            from: interfaces.filter { !isInternalInterface($0.name) },
        )
        let ttl = found.finished ? signInTTL : setupTTL
        let offer = try await LoginOfferService.replaceOffer(
            .init(userId: found.user.id, advertisedHosts: hosts, port: port, ttl: ttl, now: now),
            host: found.deviceUrl ?? hosts.first ?? "localhost",
            db: db,
        )
        await AuditService.logSystem(action: "auth.sign_in_code.issue", db: db)
        return Issued(
            code: offer.code,
            addresses: addresses(
                secureUrl: found.secureUrl, deviceUrl: found.deviceUrl, hosts: hosts, port: port,
            ),
            setupFinished: found.finished,
            minutes: Int(ttl / 60),
            port: port,
        )
    }

    /// A code the browser uses right away at another address of this Device.
    public static func issueMoveCode(userId: String, port: Int, db: DatabasePool) async throws -> String {
        let offer = try await LoginOfferService.replaceOffer(
            .init(userId: userId, advertisedHosts: [], port: port), host: "localhost", db: db,
        )
        await AuditService.logSystem(action: "auth.sign_in_code.issue", db: db)
        return offer.code
    }

    /// Networks that exist only inside this Device, so another computer can't open their addresses.
    static func isInternalInterface(_ name: String) -> Bool {
        LinuxHostNetwork.isHiddenContainerInterface(name)
            || name.hasPrefix("virbr")
            || (name.hasPrefix("bridge") && name.count == 9)
    }

    static func addresses(
        secureUrl: String?,
        deviceUrl: String?,
        hosts: [String],
        port: Int,
    ) -> [String] {
        var seen = Set<String>()
        let saved = RemoteAccessSettings.formatDeviceURL(deviceUrl, port: port)
        let local = hosts.map { RemoteAccessSettings.formatDeviceURL($0, port: port) }
        return ([secureUrl ?? "", saved] + local).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func renderText(_ issued: Issued) -> String {
        var lines: [String] = []
        if issued.addresses.isEmpty {
            lines += ["Open this address on this computer:", "  http://localhost:\(issued.port)"]
        } else {
            lines.append(
                issued.addresses.count == 1
                    ? "Open this address on your computer:"
                    : "Open one of these addresses on your computer:",
            )
            lines += issued.addresses.map { "  \($0)" }
        }
        lines += [
            "",
            issued.setupFinished ? "Enter this code to sign in:" : "Enter this code to set up BarkVisor:",
            "  \(issued.code)",
            "",
            "The code works once, in the next \(issued.minutes) minutes. "
                + "Run this command again for a new one.",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// Port the running Device wrote down, which can differ from the default.
    public static func recordedPort(dataDir: URL, fallback: Int) -> Int {
        let file = dataDir.appendingPathComponent("http.port")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return fallback }
        let port = Config.listenPort(from: text, fallback: fallback)
        return port > 0 ? port : fallback
    }
}
