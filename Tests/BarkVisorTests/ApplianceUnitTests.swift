import Foundation
import Testing

/// Installers ship one BarkVisor service and clean up after builds that ran two.
struct ApplianceUnitTests {
    private static let linuxHooks = [
        "packaging/linux/debian/postinst",
        "packaging/linux/rpm/barkvisor.spec.in",
        "packaging/linux/arch/barkvisor.install",
        "scripts/build-linux-packages.sh",
        "scripts/install-linux.sh",
    ]

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
    }

    @Test func `packages contain no daemon or server service files`() throws {
        for folder in ["Resources", "packaging/linux", "packaging/homebrew"] {
            let names = try FileManager.default
                .contentsOfDirectory(atPath: repoRoot.appendingPathComponent(folder).path)
            #expect(names.filter {
                $0.contains("barkvisor-daemon") || $0.contains("barkvisor-server")
                    || $0.contains("barkvisor.daemon") || $0.contains("barkvisor.server")
            } == [], "\(folder)")
        }
        let stage = try read("scripts/lib/linux-package-stage.sh")
        #expect(stage.contains("barkvisor.service"))
        #expect(!stage.contains("barkvisor-daemon"))
        #expect(!stage.contains("barkvisor-server"))
    }

    @Test func `linux hooks remove the two services before enabling one`() throws {
        for relative in Self.linuxHooks {
            let script = try read(relative)
            let units = "for unit in barkvisor-server.service barkvisor-daemon.service; do"
            #expect(script.contains(units), "\(relative)")
            #expect(script.contains("systemctl disable \"$unit\""), "\(relative)")
            #expect(script.contains("multi-user.target.wants/$unit"), "\(relative)")
            for verb in ["enable", "enable --now", "start", "restart", "try-restart"] {
                #expect(!script.contains("systemctl \(verb) barkvisor-daemon"), "\(relative)")
                #expect(!script.contains("systemctl \(verb) barkvisor-server"), "\(relative)")
            }
            let call = try #require(script.range(of: "\n *retire_split_services\n", options: .regularExpression))
            let enable = try #require(script.range(
                of: "systemctl enable (barkvisor.service|--now \"\\$ENABLE_UNIT\")",
                options: .regularExpression,
                range: call.upperBound ..< script.endIndex,
            ))
            #expect(call.upperBound <= enable.lowerBound, "\(relative)")
        }
    }

    @Test func `macos postinstall unloads the two jobs before loading one`() throws {
        let script = try read("scripts/postinstall.sh")
        let unload = try #require(script.range(of: "for label in dev.barkvisor.server dev.barkvisor.daemon dev.barkvisor; do"))
        let load = try #require(script.range(of: "launchctl bootstrap system /Library/LaunchDaemons/dev.barkvisor.plist"))
        #expect(unload.upperBound < load.lowerBound)
        #expect(script.contains("rm -f /Library/LaunchDaemons/dev.barkvisor.daemon.plist"))
        #expect(script.contains("rm -f /Library/LaunchDaemons/dev.barkvisor.server.plist"))
    }

    @Test func `deb upgrade does not stop the service that runs dpkg`() throws {
        let prerm = try read("packaging/linux/debian/prerm")
        let upgrade = try #require(prerm.range(of: "upgrade)"))
        let remove = try #require(prerm.range(of: "remove|deconfigure"))
        #expect(!prerm[upgrade.upperBound ..< remove.lowerBound].contains("stop_units"))
    }

    @Test func `an api only device stays api only after an upgrade`() throws {
        for relative in Self.linuxHooks where relative != "scripts/install-linux.sh" {
            let script = try read(relative)
            let agent = try #require(script.range(of: "\"$mode\" = agent ]; then"), "\(relative)")
            let keep = String(script[agent.upperBound...].prefix(while: { $0 != "}" }))
            let end = try #require(keep.range(of: "else"))
            let branch = keep[..<end.lowerBound]
            #expect(branch.contains("systemctl disable barkvisor.service"), "\(relative)")
            #expect(branch.contains("systemctl restart barkvisor-agent.service"), "\(relative)")
            #expect(!branch.contains("start barkvisor.service"), "\(relative)")
        }
    }
}
