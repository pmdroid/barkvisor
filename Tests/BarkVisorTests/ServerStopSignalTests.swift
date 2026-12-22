#if os(Linux)
    import Foundation
    import Glibc
    import Testing

    /// Runs the built server. Which code receives SIGTERM depends on every library in the
    /// process, so only the real one shows whether `systemctl stop` works.
    @Suite(.serialized)
    struct ServerStopSignalTests {
        @Test(.timeLimit(.minutes(2)), arguments: [SIGTERM, SIGINT])
        func `the server ends on a stop signal with a console connected`(signal: Int32) async throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("bv-stop-\(UUID().uuidString)")
            let sockets = dir.appendingPathComponent("run")
            try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let server = Process()
            server.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
                .deletingLastPathComponent().appendingPathComponent("BarkVisorApp")
            var environment = ProcessInfo.processInfo.environment
            environment["BARKVISOR_DATA_DIR"] = dir.path
            environment["BARKVISOR_SOCKET_DIR"] = sockets.path
            environment["BARKVISOR_PORT"] = "0"
            environment["BARKVISOR_AGENT_PORT"] = "0"
            server.environment = environment
            server.standardOutput = FileHandle.nullDevice
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer { if server.isRunning { kill(server.processIdentifier, SIGKILL) } }

            let portFile = dir.appendingPathComponent("http.port")
            var port: UInt16?
            for _ in 0 ..< 600 where port == nil && server.isRunning {
                port = (try? String(contentsOf: portFile, encoding: .utf8)).flatMap(UInt16.init)
                try await Task.sleep(for: .milliseconds(100))
            }
            // A request that never completes stands in for an open event stream.
            let connection = try openRequest(port: #require(port))
            defer { close(connection) }

            let sent = ContinuousClock.now
            kill(server.processIdentifier, signal)
            while server.isRunning, sent.duration(to: .now) < .seconds(9) {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(!server.isRunning, "still running 9 s after signal \(signal)")
            #expect(server.terminationReason == .exit)
            #expect(server.terminationStatus == 0)
        }

        private func openRequest(port: UInt16) throws -> Int32 {
            let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let status = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try #require(status == 0)
            let head = Array("POST /api/auth/login HTTP/1.1\r\nHost: x\r\nContent-Length: 9\r\n\r\n".utf8)
            try #require(write(descriptor, head, head.count) == head.count)
            return descriptor
        }
    }
#endif
