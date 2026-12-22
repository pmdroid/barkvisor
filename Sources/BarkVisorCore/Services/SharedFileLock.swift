import Foundation

/// One lock per file for the whole process.
///
/// The membership ledger, the pins and the Device registry are opened by whoever needs
/// them, each time through a new instance. Their read, change and write steps only stay
/// whole when every instance on the same file takes the same lock.
enum SharedFileLock {
    private static let registry = Registry()

    static func lock(for file: URL) -> NSLock {
        registry.lock(for: file.standardizedFileURL.path)
    }

    private final class Registry: @unchecked Sendable {
        private let guardLock = NSLock()
        private var locks: [String: NSLock] = [:]

        func lock(for path: String) -> NSLock {
            guardLock.lock()
            defer { guardLock.unlock() }
            if let existing = locks[path] { return existing }
            let created = NSLock()
            locks[path] = created
            return created
        }
    }
}
