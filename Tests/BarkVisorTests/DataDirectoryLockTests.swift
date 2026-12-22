#if !os(Windows)
    import BarkVisorCore
    import Foundation
    import Testing

    struct DataDirectoryLockTests {
        @Test func `a second holder is refused until the first lets go`() throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("bv-lock-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            var first: DataDirectoryLock? = try DataDirectoryLock.acquire(directory: dir)
            #expect(first != nil)
            let error = #expect(throws: DataDirectoryLock.AlreadyHeld.self) {
                _ = try DataDirectoryLock.acquire(directory: dir)
            }
            #expect(error?.description.contains(dir.path) == true)
            first = nil
            _ = try DataDirectoryLock.acquire(directory: dir)
        }

        @Test func `a child process does not keep the lock`() throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("bv-lock-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            var lock: DataDirectoryLock? = try DataDirectoryLock.acquire(directory: dir)
            #expect(lock != nil)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["30"]
            try child.run()
            defer { child.terminate() }
            lock = nil
            _ = try DataDirectoryLock.acquire(directory: dir)
        }
    }
#endif
