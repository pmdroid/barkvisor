import Foundation
import GRDB
import JWTKit
import Testing
@testable import BarkVisorCore

@Suite("Sign-in code (PAS-4408)")
struct SignInCodeServiceTests {
    private func makeDB() throws -> (URL, DatabasePool) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "sign-in-code-\(UUID().uuidString)",
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let database = try AppDatabase(path: dir.appendingPathComponent("db.sqlite").path)
        try database.migrate()
        return (dir, database.pool)
    }

    private func makeKeys() async -> JWTKeyCollection {
        let keys = JWTKeyCollection()
        await keys.add(hmac: .init(from: "sign-in-code-secret"), digestAlgorithm: .sha256)
        return keys
    }

    private func finishSetup(_ pool: DatabasePool, library: URL) async throws {
        try await pool.write { db in
            var user = try User.ensureSetupAdmin(db)
            user.password = "hashed"
            try user.update(db)
            try AppSetting(key: LibrarySettings.imageDirectoryKey, value: library.path).save(db)
        }
    }

    @Test func `a fresh Device gets a setup code for an hour`() async throws {
        let (dir, pool) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let issued = try await SignInCodeService.issue(
            db: pool, port: 7_777, joinedHome: false, interfaces: [],
        )
        #expect(!issued.setupFinished)
        #expect(issued.minutes == 60)
        #expect(PairingCode.isValid(issued.code))
        #expect(issued.addresses.isEmpty)
        let hasAdmin = try await pool.read { try User.hasProvisionedAdmin($0) }
        #expect(!hasAdmin)
    }

    @Test func `a Device in use gets a short sign-in code`() async throws {
        let (dir, pool) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await finishSetup(pool, library: dir)
        let now = Date()
        let issued = try await SignInCodeService.issue(
            db: pool, port: 7_777, joinedHome: false, interfaces: [], now: now,
        )
        #expect(issued.setupFinished)
        #expect(issued.minutes == 10)
        let keys = await makeKeys()
        await #expect(throws: BarkVisorError.self) {
            try await LoginOfferService.redeem(
                code: issued.code, keys: keys, db: pool, now: now.addingTimeInterval(11 * 60),
            )
        }
        let session = try await LoginOfferService.redeem(
            code: issued.code.lowercased(), keys: keys, db: pool, now: now,
        )
        #expect(session.user.username == "admin")
    }

    @Test func `a new code replaces the last one`() async throws {
        let (dir, pool) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try await SignInCodeService.issue(
            db: pool, port: 7_777, joinedHome: false, interfaces: [],
        )
        let second = try await SignInCodeService.issue(
            db: pool, port: 7_777, joinedHome: false, interfaces: [],
        )
        let keys = await makeKeys()
        await #expect(throws: BarkVisorError.self) {
            try await LoginOfferService.redeem(code: first.code, keys: keys, db: pool)
        }
        _ = try await LoginOfferService.redeem(code: second.code, keys: keys, db: pool)
    }

    @Test func `addresses carry the saved name first and the port in use`() {
        #expect(
            SignInCodeService.addresses(
                secureUrl: nil,
                deviceUrl: "studio.tail1234.ts.net", hosts: ["192.168.1.20"], port: 8_080,
            ) == ["https://studio.tail1234.ts.net", "http://192.168.1.20:8080"],
        )
        #expect(
            SignInCodeService.addresses(
                secureUrl: nil,
                deviceUrl: "192.168.1.20", hosts: ["192.168.1.20"], port: 7_777,
            ) == ["http://192.168.1.20:7777"],
        )
        #expect(
            SignInCodeService.addresses(
                secureUrl: "https://bark.example.com",
                deviceUrl: nil, hosts: ["192.168.1.20"], port: 7_777,
            ) == ["https://bark.example.com", "http://192.168.1.20:7777"],
        )
    }

    @Test func `only addresses another computer can open are printed`() async throws {
        let (dir, pool) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let issued = try await SignInCodeService.issue(
            db: pool,
            port: 7_777,
            joinedHome: false,
            interfaces: [
                HostInterfaceInfo(name: "docker0", ipAddress: "172.17.0.1"),
                HostInterfaceInfo(name: "br-0123456789ab", ipAddress: "172.18.0.1"),
                HostInterfaceInfo(name: "virbr0", ipAddress: "192.168.122.1"),
                HostInterfaceInfo(name: "bridge100", ipAddress: "192.168.64.1"),
                HostInterfaceInfo(name: "br0", ipAddress: "192.168.1.20"),
            ],
        )
        #expect(issued.addresses == ["http://192.168.1.20:7777"])
    }

    @Test func `the printed text says where to go and what to enter`() {
        let text = SignInCodeService.renderText(
            .init(
                code: "ABCD-EFGH",
                addresses: ["http://192.168.1.20:7777"],
                setupFinished: false,
                minutes: 60,
                port: 7_777,
            ),
        )
        #expect(text.contains("Open this address on your computer:\n  http://192.168.1.20:7777\n"))
        #expect(text.contains("Enter this code to set up BarkVisor:\n  ABCD-EFGH\n"))
        #expect(text.contains("in the next 60 minutes"))
        let offline = SignInCodeService.renderText(
            .init(code: "ABCD-EFGH", addresses: [], setupFinished: true, minutes: 10, port: 8_080),
        )
        #expect(offline.contains("http://localhost:8080"))
        #expect(offline.contains("Enter this code to sign in:"))
    }

    @Test func `the port comes from the running Device`() throws {
        let (dir, _) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(SignInCodeService.recordedPort(dataDir: dir, fallback: 7_777) == 7_777)
        try "8123\n".write(
            to: dir.appendingPathComponent("http.port"), atomically: true, encoding: .utf8,
        )
        #expect(SignInCodeService.recordedPort(dataDir: dir, fallback: 7_777) == 8_123)
    }

    @Test func `it does not make a database for a Device that never ran`() throws {
        let (dir, _) = try makeDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = dir.appendingPathComponent("db.sqlite")
        #expect(SignInCodeService.dataAccess(dataDir: dir, database: database) == .ready)
        let missing = dir.appendingPathComponent("missing")
        #expect(
            SignInCodeService.dataAccess(
                dataDir: missing, database: missing.appendingPathComponent("db.sqlite"),
            ) == .notStarted,
        )
    }
}
