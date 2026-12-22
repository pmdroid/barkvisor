import Foundation
import Testing
@testable import BarkVisorCore

@Suite("Tailscale address (PAS-4408)")
struct TailscaleServeTests {
    /// Answers like the `tailscale` command and remembers what was run.
    private final class FakeTailscale: @unchecked Sendable {
        private let lock = NSLock()
        private var _commands: [String] = []
        private var _serve: String
        let status: String
        let serveOutput: PartialCommandResult
        let serveAfter: String?

        init(
            status: String = FakeTailscale.online,
            serve: String = "{}",
            output: PartialCommandResult = .init(timedOut: false, exitCode: 0, output: ""),
            after: String? = nil,
        ) {
            self.status = status
            _serve = serve
            serveOutput = output
            serveAfter = after
        }

        static let online = """
        {"Self":{"DNSName":"studio.tail1234.ts.net.","TailscaleIPs":["100.80.1.2"]}}
        """

        var commands: [String] {
            lock.withLock { _commands }
        }

        func run(_ arguments: [String]) -> PartialCommandResult {
            lock.withLock {
                func ok(_ text: String) -> PartialCommandResult {
                    .init(timedOut: false, exitCode: 0, output: text)
                }
                if arguments == ["status", "--json"] { return ok(status) }
                if arguments == ["serve", "status", "--json"] { return ok(_serve) }
                _commands.append(arguments.joined(separator: " "))
                if let serveAfter { _serve = serveAfter }
                return serveOutput
            }
        }

        func serve(executable: String? = "/usr/bin/tailscale") -> TailscaleServe {
            TailscaleServe(port: 7_777, executable: executable) { _, arguments, _ in self.run(arguments) }
        }
    }

    private static func config(_ port: Int, proxy: String, name: String = "studio.tail1234.ts.net") -> String {
        """
        {"TCP":{"\(port)":{"HTTPS":true}},
         "Web":{"\(name):\(port)":{"Handlers":{"/":{"Proxy":"\(proxy)"}}}}}
        """
    }

    private static let ours = "http://127.0.0.1:7777"

    @Test func `turning it on serves BarkVisor at the Tailscale name`() throws {
        let fake = FakeTailscale(after: Self.config(443, proxy: Self.ours))
        #expect(fake.serve().state() == .init(
            installed: true, connected: true, name: "studio.tail1234.ts.net", url: nil,
        ))
        #expect(try fake.serve().turnOn() == .serving(url: "https://studio.tail1234.ts.net"))
        #expect(fake.commands == ["serve --bg 7777"])
    }

    @Test func `an address that is already on is used as it is`() throws {
        let fake = FakeTailscale(serve: Self.config(8_443, proxy: "http://localhost:7777"))
        #expect(try fake.serve().turnOn() == .serving(url: "https://studio.tail1234.ts.net:8443"))
        #expect(fake.commands.isEmpty)
    }

    @Test func `another app keeps the address it has`() throws {
        let other = Self.config(443, proxy: "http://127.0.0.1:3000")
        let fake = FakeTailscale(serve: other, after: Self.config(8_443, proxy: Self.ours))
        #expect(try fake.serve().turnOn() == .serving(url: "https://studio.tail1234.ts.net:8443"))
        #expect(fake.commands == ["serve --bg --https=8443 7777"])

        let full = FakeTailscale(serve: #"{"TCP":{"443":{"TCPForward":"x"},"8443":{},"10000":{}}}"#)
        #expect(throws: BarkVisorError.self) { try full.serve().turnOn() }
        #expect(full.commands.isEmpty)
    }

    @Test func `a leftover under an earlier name does not take the port`() throws {
        let fake = FakeTailscale(
            serve: Self.config(443, proxy: Self.ours, name: "old.tail1234.ts.net"),
            after: Self.config(443, proxy: Self.ours),
        )
        #expect(fake.serve().state().url == nil)
        #expect(try fake.serve().turnOn() == .serving(url: "https://studio.tail1234.ts.net"))
    }

    @Test func `the page that allows HTTPS is passed on while the command waits`() throws {
        let page = "https://login.tailscale.com/f/serve?node=abc"
        let fake = FakeTailscale(output: .init(
            timedOut: true, exitCode: -1,
            output: "\nServe is not enabled on your tailnet.\nTo enable, visit:\n\n         \(page)\n",
        ))
        #expect(try fake.serve().turnOn() == .needsApproval(page: page))
    }

    @Test(arguments: [
        "https://login.tailscale.com.evil.example/f/serve",
        "http://login.tailscale.com/f/serve",
        "https://user@login.tailscale.com/f/serve",
        "https://evil.example/?login.tailscale.com",
    ])
    func `only Tailscale's own page counts`(address: String) {
        #expect(TailscaleServe.approvalPage(in: "visit \(address) now") == nil)
    }

    @Test func `without permission the person gets the command to run`() throws {
        let fake = FakeTailscale(output: .init(
            timedOut: false, exitCode: 1,
            output: "sending serve config: Access denied: serve config denied\n",
        ))
        #expect(try fake.serve().turnOn() == .needsCommand("sudo tailscale serve --bg 7777"))
    }

    @Test func `a missing, signed-out or nameless Tailscale says what to do`() {
        let missing = FakeTailscale()
        #expect(missing.serve(executable: nil).state().installed == false)
        #expect(throws: BarkVisorError.self) { try missing.serve(executable: nil).turnOn() }

        let signedOut = FakeTailscale(status: #"{"Self":{"DNSName":"studio.tail1234.ts.net."}}"#)
        let state = signedOut.serve().state()
        #expect(state.installed && !state.connected && state.name == nil)
        #expect(throws: BarkVisorError.self) { try signedOut.serve().turnOn() }

        let nameless = FakeTailscale(status: #"{"Self":{"DNSName":"","TailscaleIPs":["100.80.1.2"]}}"#)
        #expect(throws: BarkVisorError.self) { try nameless.serve().turnOn() }
        #expect(missing.commands + signedOut.commands + nameless.commands == [])
    }

    #if !os(Windows)
        @Test func `a command that waits is stopped and its words are kept`() throws {
            let started = Date()
            let waiting = try PlatformProcess.runKeepingOutput(
                path: "/bin/sh", arguments: ["-c", "echo visit; sleep 30; true"], timeout: 1,
            )
            #expect(waiting.timedOut)
            #expect(!waiting.succeeded)
            #expect(waiting.output == "visit\n")
            #expect(Date().timeIntervalSince(started) < 15)

            let failed = try PlatformProcess.runKeepingOutput(
                path: "/bin/sh", arguments: ["-c", "echo no >&2; exit 3"], timeout: 10,
            )
            #expect(!failed.timedOut)
            #expect(failed.exitCode == 3)
            #expect(failed.output == "no\n")
        }
    #endif
}
