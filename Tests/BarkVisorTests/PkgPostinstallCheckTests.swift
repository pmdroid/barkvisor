import BarkVisorCore
import Foundation
import Testing

/// Runs `scripts/postinstall.sh --check` with stand-ins for `launchctl` and `curl`.
/// The health body is encoded from the type the server answers with.
struct PkgPostinstallCheckTests {
    private struct Result {
        var status: Int32
        var output: String
        var outcome: PackageUpdateOutcome.Record?
    }

    private func check(launchd: String, health: String?, staleOutcome: Bool = false) throws -> Result {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pkg-check-\(UUID().uuidString)")
        let bin = tmp.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let body = tmp.appendingPathComponent("health.json")
        if let health { try Data(health.utf8).write(to: body) }
        try stub("launchctl", in: bin, "echo '\(launchd)'")
        try stub("curl", in: bin, "cat '\(body.path)'")
        let outcome = tmp.appendingPathComponent("update-outcome.json")
        if staleOutcome {
            try Data(#"{"status":"failed","detail":"earlier update"}"#.utf8).write(to: outcome)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [root.appendingPathComponent("scripts/postinstall.sh").path, "--check"]
        proc.environment = [
            "PATH": "\(bin.path):/usr/bin:/bin",
            "BARKVISOR_OUTCOME_FILE": outcome.path,
            "BARKVISOR_HEALTH_ATTEMPTS": "2",
            "BARKVISOR_HEALTH_SLEEP": "0.1",
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return Result(
            status: proc.terminationStatus,
            output: String(data: data, encoding: .utf8) ?? "",
            outcome: PackageUpdateOutcome.load(from: tmp),
        )
    }

    private func stub(_ name: String, in bin: URL, _ command: String) throws {
        let url = bin.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(command)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func liveHealth(_ status: String = "ok") throws -> String {
        let health = ProcessHealthStatus(status: status, checks: [], updatedAt: "2026-12-22T00:00:00Z")
        return try #require(String(data: JSONEncoder().encode(health), encoding: .utf8))
    }

    @Test func `the health answer the server gives passes and clears an earlier failure`() throws {
        for status in ["ok", "degraded"] {
            let result = try check(launchd: "state = running", health: liveHealth(status), staleOutcome: true)
            #expect(result.status == 0, "\(result.output)")
            #expect(result.outcome == nil)
        }
    }

    @Test func `a service that is not running or not answering fails the install`() throws {
        let health = try liveHealth()
        for (launchd, body) in [("state = spawn scheduled", health), ("state = running", nil), ("state = running", "<html>")] {
            let result = try check(launchd: launchd, health: body)
            #expect(result.status != 0)
            #expect(result.output.contains("did not start"))
            #expect(result.outcome?.status == "failed")
        }
    }

    @Test func `the package runs the check after it loads the service`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(
            contentsOf: root.appendingPathComponent("scripts/postinstall.sh"), encoding: .utf8,
        )
        #expect(script.contains("launchctl bootstrap system /Library/LaunchDaemons/dev.barkvisor.plist\ncheck_service\n"))
        #expect(!script.contains("BarkDaemon"))
        #expect(!script.contains("BarkServer"))
    }
}
