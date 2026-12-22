import Foundation

/// Pairwise pin of a peer Device certificate (PAS-76).
///
/// Fingerprints are SHA-256 of the leaf certificate DER, lowercase hex.
/// Pairing (PAS-45) writes pins; this ticket only stores and looks them up.
public struct PeerPin: Codable, Sendable, Equatable {
    public var hostId: String
    public var fingerprint: String
    public var pinnedAt: String

    public init(hostId: String, fingerprint: String, pinnedAt: String) {
        self.hostId = hostId
        self.fingerprint = fingerprint.lowercased()
        self.pinnedAt = pinnedAt
    }
}

/// File-backed pairwise pin store at `dataDir/agent/pins.json`.
///
/// Independent of SQLite so local VM runtime (PAS-47/90) does not depend
/// on mesh trust material.
public final class PeerPinStore: @unchecked Sendable {
    public static let fileName = "pins.json"

    public let fileURL: URL
    private let lock: NSLock
    /// Handshake reads this cache so the NIO loop does not decode `pins.json`.
    /// Reloaded when the on-disk generation (mtime/size) changes so pairing
    /// and the agent listener stay consistent without sharing an instance.
    private var cachedPins: [PeerPin]?
    private var cachedGeneration: FileGeneration?

    public convenience init(dataDir: URL) {
        self.init(
            fileURL: dataDir
                .appendingPathComponent(HomeCAService.agentDirectoryName)
                .appendingPathComponent(Self.fileName),
        )
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.lock = SharedFileLock.lock(for: fileURL)
    }

    public func load() throws -> [PeerPin] {
        lock.lock()
        defer { lock.unlock() }
        let generation = fileGenerationLocked()
        if let cachedPins, cachedGeneration == generation {
            return cachedPins
        }
        do {
            let pins = try loadLocked()
            cachedPins = pins
            cachedGeneration = generation
            return pins
        } catch {
            if let cachedPins {
                cachedGeneration = generation
                return cachedPins
            }
            throw error
        }
    }

    public func contains(fingerprint: String) throws -> Bool {
        let needle = fingerprint.lowercased()
        return try load().contains { $0.fingerprint == needle }
    }

    public func pin(forHostId hostId: String) throws -> PeerPin? {
        try load().first { $0.hostId == hostId }
    }

    @discardableResult
    public func pin(hostId: String, fingerprint: String, now: Date = Date()) throws -> PeerPin {
        let entry = PeerPin(
            hostId: hostId,
            fingerprint: fingerprint,
            pinnedAt: iso8601.string(from: now),
        )
        lock.lock()
        defer { lock.unlock() }
        var pins = try loadLocked()
        pins.removeAll {
            $0.hostId == hostId || $0.fingerprint == entry.fingerprint
        }
        pins.append(entry)
        try persistLocked(pins)
        return entry
    }

    /// Replace every pin row for one peer with exactly `fingerprints`.
    ///
    /// Membership and pins record the same whole-certificate fingerprints, so
    /// a renewal rewrites the peer's rows in one write instead of appending
    /// rows that would keep a superseded certificate trusted. Rows for other
    /// Devices and rows for a different Device holding the same fingerprint
    /// are left alone so this never widens trust.
    @discardableResult
    public func set(
        hostId: String,
        fingerprints: [String],
        now: Date = Date(),
    ) throws -> [PeerPin] {
        let wanted = orderedUnique(fingerprints)
        lock.lock()
        defer { lock.unlock() }
        var pins = try loadLocked()
        pins.removeAll { $0.hostId.caseInsensitiveCompare(hostId) == .orderedSame }
        for fingerprint in wanted {
            pins.append(
                PeerPin(hostId: hostId, fingerprint: fingerprint, pinnedAt: iso8601.string(from: now)),
            )
        }
        try persistLocked(pins)
        return pins.filter { $0.hostId.caseInsensitiveCompare(hostId) == .orderedSame }
    }

    /// Pin rows recorded for one peer, in insertion order.
    public func fingerprints(forHostId hostId: String) throws -> [String] {
        try load().filter { $0.hostId.caseInsensitiveCompare(hostId) == .orderedSame }
            .map(\.fingerprint)
    }

    private func orderedUnique(_ fingerprints: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in fingerprints {
            let fingerprint = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !fingerprint.isEmpty, seen.insert(fingerprint).inserted else { continue }
            result.append(fingerprint)
        }
        return result
    }

    public func unpin(hostId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var pins = try loadLocked()
        pins.removeAll { $0.hostId == hostId }
        try persistLocked(pins)
    }

    private func loadLocked() throws -> [PeerPin] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw PeerPinStoreError.corruptMaterial(
                "unable to read pins.json: \(error.localizedDescription)",
            )
        }
        do {
            return try JSONDecoder().decode([PeerPin].self, from: data)
        } catch {
            throw PeerPinStoreError.corruptMaterial(
                "unable to decode pins.json: \(error.localizedDescription)",
            )
        }
    }

    private func persistLocked(_ pins: [PeerPin]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(pins)
        try data.write(to: fileURL, options: [.atomic])
        try PrivateFileAccess.restrict(path: fileURL.path)
        cachedPins = pins
        cachedGeneration = fileGenerationLocked()
    }

    private struct FileGeneration: Equatable {
        var exists: Bool
        var modified: TimeInterval
        var size: UInt64
    }

    private func fileGenerationLocked() -> FileGeneration {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let attrs else {
            return FileGeneration(exists: false, modified: 0, size: 0)
        }
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        return FileGeneration(exists: true, modified: modified, size: size)
    }
}

public enum PeerPinStoreError: Error, LocalizedError, Sendable, Equatable {
    case corruptMaterial(String)

    public var errorDescription: String? {
        switch self {
        case let .corruptMaterial(reason): "Peer pin store is corrupt: \(reason)"
        }
    }
}
