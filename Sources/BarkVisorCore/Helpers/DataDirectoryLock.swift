import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Holds a data folder for one BarkVisor process. Two processes on the same folder
/// would start, stop and recover the same workloads.
///
/// The kernel drops the lock when the process ends, so a crash leaves nothing to clean
/// up. The descriptor closes on exec: QEMU outlives this process and must not keep it.
public final class DataDirectoryLock: @unchecked Sendable {
    public struct AlreadyHeld: Error, CustomStringConvertible {
        public let directory: String

        public var description: String {
            "Another BarkVisor is already running on \(directory). Stop it first, "
                + "or set BARKVISOR_DATA_DIR to a different folder."
        }
    }

    public static let fileName = "barkvisor.lock"

    #if !os(Windows)
        private let descriptor: Int32

        private init(descriptor: Int32) {
            self.descriptor = descriptor
        }

        deinit {
            close(descriptor)
        }

        public static func acquire(directory: URL) throws -> DataDirectoryLock {
            let path = directory.appendingPathComponent(fileName).path
            let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(descriptor)
                if code == EWOULDBLOCK { throw AlreadyHeld(directory: directory.path) }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            return DataDirectoryLock(descriptor: descriptor)
        }
    #endif
}
