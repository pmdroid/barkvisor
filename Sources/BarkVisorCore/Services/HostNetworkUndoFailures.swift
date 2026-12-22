import Foundation

/// A host network change that nobody kept and that could not be undone.
public struct HostNetworkUndoFailure: Codable, Sendable, Equatable {
    public var target: String
    public var error: String
    /// Commands that remove what the change left behind, in order. May be empty.
    public var cleanup: [String]

    public init(target: String, error: String, cleanup: [String] = []) {
        self.target = target
        self.error = error
        self.cleanup = cleanup
    }
}

/// What the reaper could not undo, for the log, the console, and to space out retries.
/// Kept in memory: a restart tries again and finds out for itself.
public final class HostNetworkUndoFailures: @unchecked Sendable {
    public static let shared = HostNetworkUndoFailures()

    /// Each try runs network tools that can drop the Device's connection, so a target
    /// that failed waits this long instead of the two seconds between reaps.
    public static let retryDelay: TimeInterval = 60

    private struct Entry {
        var failure: HostNetworkUndoFailure
        var failedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init() {}

    public var current: [HostNetworkUndoFailure] {
        lock.withLock { entries.values.map(\.failure).sorted { $0.target < $1.target } }
    }

    /// Logs the first time and whenever the reason changes, not on every retry.
    public func record(_ failure: HostNetworkUndoFailure, now: Date = Date()) {
        let known = lock.withLock {
            let previous = entries[failure.target]?.failure
            entries[failure.target] = Entry(failure: failure, failedAt: now)
            return previous?.error == failure.error
        }
        guard !known else { return }
        Log.server.error(
            "Could not undo the unconfirmed network change on \(failure.target): \(failure.error). Trying again every \(Int(Self.retryDelay)) seconds.",
        )
    }

    public func shouldTry(_ target: String, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let entry = entries[target] else { return true }
            return now.timeIntervalSince(entry.failedAt) >= Self.retryDelay
        }
    }

    public func clear(_ target: String) {
        lock.withLock { entries[target] = nil }
    }

    /// Forgets targets that no longer have anything to undo.
    public func keepOnly(_ targets: [String]) {
        lock.withLock { entries = entries.filter { targets.contains($0.key) } }
    }
}
