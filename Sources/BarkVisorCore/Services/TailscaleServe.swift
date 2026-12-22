import Foundation

/// Turns on the HTTPS address that Tailscale gives this Device, so passkeys work on it.
/// Reads and changes Tailscale only through its own command.
public struct TailscaleServe: Sendable {
    public struct State: Codable, Sendable, Equatable {
        public var installed: Bool
        public var connected: Bool
        /// This Device's Tailscale name, without a trailing dot.
        public var name: String?
        /// Set when Tailscale already serves BarkVisor over HTTPS.
        public var url: String?
    }

    public enum Outcome: Sendable, Equatable {
        case serving(url: String)
        /// Tailscale's own page, where the owner of the network allows HTTPS once.
        case needsApproval(page: String)
        /// BarkVisor may not change Tailscale here, so the person runs this on the Device.
        case needsCommand(String)
    }

    public typealias Run = @Sendable (_ path: String, _ arguments: [String], _ timeout: TimeInterval) throws
        -> PartialCommandResult

    /// The HTTPS ports Tailscale documents, in the order people would want them.
    static let httpsPorts = [443, 8_443, 10_000]
    static let approvalHost = "login.tailscale.com"

    let port: Int
    let executable: String?
    let run: Run

    public init(
        port: Int,
        executable: String? = TailscaleProbe.findExecutable(),
        run: @escaping Run = { try PlatformProcess.runKeepingOutput(path: $0, arguments: $1, timeout: $2) },
    ) {
        self.port = port
        self.executable = executable
        self.run = run
    }

    public func state() -> State {
        guard let executable else {
            return State(installed: false, connected: false, name: nil, url: nil)
        }
        let status = try? run(executable, ["status", "--json"], 3)
        let parsed = status.flatMap { $0.succeeded ? TailscaleProbe.parseStatusJSON($0.output) : nil }
        let connected = parsed?.ip != nil
        let name = connected ? parsed?.dnsName : nil
        return State(
            installed: true,
            connected: connected,
            name: name,
            url: name.flatMap { serveConfig(executable).url(name: $0, target: port) },
        )
    }

    public func turnOn() throws -> Outcome {
        let current = state()
        guard let executable, current.installed else {
            throw BarkVisorError.badRequest("Tailscale is not installed on this Device.")
        }
        guard current.connected else {
            throw BarkVisorError.badRequest("Tailscale is not connected on this Device. Sign in to it first.")
        }
        guard let name = current.name else {
            throw BarkVisorError.badRequest(
                "This Device has no Tailscale name. Turn on MagicDNS in the Tailscale admin console.",
            )
        }
        if let url = current.url { return .serving(url: url) }
        let config = serveConfig(executable)
        guard let httpsPort = Self.httpsPorts.first(where: { config.isFree($0, target: port) }) else {
            throw BarkVisorError.conflict(
                "Tailscale already uses ports 443, 8443 and 10000 on this Device for something else.",
            )
        }
        let arguments = ["serve", "--bg"] + (httpsPort == 443 ? [] : ["--https=\(httpsPort)"]) + ["\(port)"]
        // Without permission for HTTPS the command prints a page to open and then waits for it.
        let result = try run(executable, arguments, 8)
        if let url = serveConfig(executable).url(name: name, target: port) {
            return .serving(url: url)
        }
        if let page = Self.approvalPage(in: result.output) {
            return .needsApproval(page: page)
        }
        if Self.isPermissionProblem(result.output) {
            return .needsCommand((["sudo", "tailscale"] + arguments).joined(separator: " "))
        }
        let said = result.output.split(whereSeparator: \.isNewline).first.map(String.init)
        throw BarkVisorError.badRequest(
            said.map { "Tailscale could not turn on the address: \($0)" }
                ?? "Tailscale could not turn on the address.",
        )
    }

    private func serveConfig(_ executable: String) -> ServeConfig {
        guard let result = try? run(executable, ["serve", "status", "--json"], 3), result.succeeded,
              let data = result.output.data(using: .utf8),
              let config = try? JSONDecoder().decode(ServeConfig.self, from: data)
        else { return ServeConfig() }
        return config
    }

    static func approvalPage(in output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).map(String.init).first { word in
            guard let url = URL(string: word) else { return false }
            return url.scheme == "https" && url.host == approvalHost && url.user == nil && url.port == nil
        }
    }

    static func isPermissionProblem(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("access denied") || text.contains("--operator") || text.contains("permission denied")
    }

    /// What `tailscale serve status --json` prints. An empty object when nothing is served.
    struct ServeConfig: Decodable {
        struct Web: Decodable {
            var handlers: [String: Handler]?
            enum CodingKeys: String, CodingKey { case handlers = "Handlers" }
        }

        struct Handler: Decodable {
            var proxy: String?
            enum CodingKeys: String, CodingKey { case proxy = "Proxy" }
        }

        struct Port: Decodable {}

        var tcp: [String: Port]?
        var web: [String: Web]?

        enum CodingKeys: String, CodingKey {
            case tcp = "TCP"
            case web = "Web"
        }

        func url(name: String, target: Int) -> String? {
            let port = TailscaleServe.httpsPorts.first {
                Self.isOurs(web?["\(name):\($0)"], target: target)
            }
            return port.map { $0 == 443 ? "https://\(name)" : "https://\(name):\($0)" }
        }

        /// Free also means left over from BarkVisor under an earlier name. Another app keeps its port.
        func isFree(_ port: Int, target: Int) -> Bool {
            guard tcp?["\(port)"] != nil else { return true }
            let entries = (web ?? [:]).filter { $0.key.hasSuffix(":\(port)") }.values
            return !entries.isEmpty
                && entries.allSatisfy { Self.isOurs($0, target: target) && $0.handlers?.count == 1 }
        }

        private static func isOurs(_ web: Web?, target: Int) -> Bool {
            guard let proxy = web?.handlers?["/"]?.proxy, let url = URL(string: proxy),
                  let host = url.host
            else { return false }
            return url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host) && url.port == target
        }
    }
}
