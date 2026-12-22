import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(WinSDK)
    import WinSDK
#endif

#if os(Windows)
    // swiftlint:disable type_name
    public typealias pid_t = Int32
    public typealias uid_t = UInt32
    public typealias gid_t = UInt32
    // swiftlint:enable type_name

    public let SIGTERM: Int32 = 15
    public let SIGKILL: Int32 = 9
    public let SIGINT: Int32 = 2
    public let SIGUSR1: Int32 = 10

    func usleep(_ usec: UInt32) {
        let ms = (usec + 999) / 1_000
        Sleep(DWORD(ms == 0 && usec > 0 ? 1 : ms))
    }

    func openWindowsProcess(_ pid: Int32, terminate: Bool) -> HANDLE? {
        var access = UInt32(truncatingIfNeeded: PROCESS_QUERY_LIMITED_INFORMATION)
        if terminate {
            access |= UInt32(truncatingIfNeeded: PROCESS_TERMINATE)
        }
        let handle = OpenProcess(DWORD(access), false, DWORD(UInt32(bitPattern: pid)))
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        return handle
    }

    @discardableResult
    func kill(_ pid: Int32, _ signal: Int32) -> Int32 {
        guard pid > 0 else { return -1 }
        guard let handle = openWindowsProcess(pid, terminate: signal != 0) else { return -1 }
        defer { CloseHandle(handle) }
        var code: DWORD = 0
        guard GetExitCodeProcess(handle, &code) else { return -1 }
        if code != DWORD(truncatingIfNeeded: STILL_ACTIVE) { return -1 }
        if signal == 0 { return 0 }
        return TerminateProcess(handle, 1) ? 0 : -1
    }
#endif

/// Result of a short-lived synchronous process run.
public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool {
        exitCode == 0
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

/// Result of a run that may have been stopped at its timeout, with what it printed until then.
public struct PartialCommandResult: Sendable {
    public let timedOut: Bool
    public let exitCode: Int32
    public let output: String

    public init(timedOut: Bool, exitCode: Int32, output: String) {
        self.timedOut = timedOut
        self.exitCode = exitCode
        self.output = output
    }

    public var succeeded: Bool {
        !timedOut && exitCode == 0
    }
}

public enum PlatformProcess {
    /// Best-effort argv for a live process, or nil.
    public static func arguments(pid: Int32) -> [String]? {
        #if os(macOS)
            return darwinArguments(pid: pid)
        #elseif os(Linux)
            return linuxArguments(pid: pid)
        #else
            return nil
        #endif
    }

    /// Best-effort absolute path for a process executable, or nil.
    public static func executablePath(pid: Int32) -> String? {
        #if os(macOS)
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let ret = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard ret > 0 else { return nil }
            return String(cString: pathBuffer)
        #elseif os(Linux)
            let link = "/proc/\(pid)/exe"
            var buf = [CChar](repeating: 0, count: 4_096)
            let n = readlink(link, &buf, buf.count - 1)
            guard n > 0 else { return nil }
            return String(cString: buf)
        #elseif os(Windows)
            return windowsExecutablePath(pid: pid)
        #else
            return nil
        #endif
    }

    /// Run a **short-lived** command to completion and capture stdout/stderr.
    ///
    /// Use for: qemu-img, mkisofs/genisoimage, lsusb, ioreg, tar, `which`, etc.
    /// **Do not** use for long-lived or interactive processes (QEMU, swtpm, QMP, streaming).
    ///
    /// - Parameters:
    ///   - executable: Absolute path to the binary.
    ///   - arguments: argv after the program name.
    ///   - timeout: Optional wall-clock timeout; process is terminated if exceeded.
    ///     Pass `nil` to wait indefinitely (prefer a bound for production call sites).
    public static func run(
        executable: URL,
        arguments: [String] = [],
        timeout: TimeInterval? = 60,
        currentDirectory: URL? = nil,
        extraEnvironment: [String: String]? = nil,
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        if let extraEnvironment {
            var env = ProcessInfo.processInfo.environment
            for (key, value) in extraEnvironment {
                env[key] = value
            }
            process.environment = env
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let exitFlag = ExitFlag()
        process.terminationHandler = { _ in
            exitFlag.mark()
        }
        try process.run()
        outPipe.fileHandleForWriting.closeFile()
        errPipe.fileHandleForWriting.closeFile()

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let outThread = Thread {
            stdoutBox.append(outHandle.readDataToEndOfFile())
        }
        let errThread = Thread {
            stderrBox.append(errHandle.readDataToEndOfFile())
        }
        outThread.start()
        errThread.start()

        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while !exitFlag.isExited {
            if let deadline, let timeout, Date() >= deadline {
                #if !os(Windows)
                    kill(process.processIdentifier, SIGKILL)
                #else
                    process.terminate()
                #endif
                let killDeadline = Date().addingTimeInterval(2)
                while !exitFlag.isExited, Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if exitFlag.isExited { process.waitUntilExit() }
                throw BarkVisorError.timeout(
                    "Process \(executable.lastPathComponent) timed out after \(Int(timeout))s",
                )
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        let drainDeadline = deadline?.addingTimeInterval(2)
        while !outThread.isFinished || !errThread.isFinished {
            if let drainDeadline, Date() >= drainDeadline {
                throw BarkVisorError.timeout("Process \(executable.lastPathComponent) output did not close")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: stdoutBox.data,
            stderr: stderrBox.data,
        )
    }

    /// Convenience: run from an absolute path string.
    public static func run(
        path: String,
        arguments: [String] = [],
        timeout: TimeInterval? = 60,
        currentDirectory: URL? = nil,
    ) throws -> CommandResult {
        try run(
            executable: URL(fileURLWithPath: path),
            arguments: arguments,
            timeout: timeout,
            currentDirectory: currentDirectory,
            extraEnvironment: nil,
        )
    }

    public static func run(
        path: String,
        arguments: [String] = [],
        timeout: TimeInterval? = 60,
        currentDirectory: URL? = nil,
        extraEnvironment: [String: String]?,
    ) throws -> CommandResult {
        try run(
            executable: URL(fileURLWithPath: path),
            arguments: arguments,
            timeout: timeout,
            currentDirectory: currentDirectory,
            extraEnvironment: extraEnvironment,
        )
    }

    /// Like `run`, for a command that prints something useful and then waits for a person.
    /// At the timeout the process is stopped and its output so far is returned.
    public static func runKeepingOutput(
        path: String,
        arguments: [String],
        timeout: TimeInterval,
    ) throws -> PartialCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let box = DataBox()
        let exitFlag = ExitFlag()
        process.terminationHandler = { _ in exitFlag.mark() }
        try process.run()
        pipe.fileHandleForWriting.closeFile()
        let handle = pipe.fileHandleForReading
        // Piece by piece: a child of the command can hold the pipe open after the command is gone.
        let reader = Thread {
            while case let chunk = handle.availableData, !chunk.isEmpty {
                box.append(chunk)
            }
        }
        reader.start()

        let deadline = Date().addingTimeInterval(timeout)
        while !exitFlag.isExited, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let timedOut = !exitFlag.isExited
        if timedOut {
            #if !os(Windows)
                kill(process.processIdentifier, SIGKILL)
            #else
                process.terminate()
            #endif
        }
        let drainDeadline = Date().addingTimeInterval(1)
        while !exitFlag.isExited || !reader.isFinished, Date() < drainDeadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if exitFlag.isExited { process.waitUntilExit() }
        return PartialCommandResult(
            timedOut: timedOut,
            exitCode: timedOut || !exitFlag.isExited ? -1 : process.terminationStatus,
            output: String(data: box.data, encoding: .utf8) ?? "",
        )
    }

    // MARK: - Helpers

    #if os(macOS)
        private static func darwinArguments(pid: Int32) -> [String]? {
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
                return nil
            }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
            var argc: Int32 = 0
            memcpy(&argc, buf, MemoryLayout<Int32>.size)
            guard argc > 0 else { return nil }
            var index = MemoryLayout<Int32>.size
            while index < size, buf[index] != 0 {
                index += 1
            }
            while index < size, buf[index] == 0 {
                index += 1
            }
            var args: [String] = []
            args.reserveCapacity(Int(argc))
            for _ in 0 ..< argc {
                guard index < size else { break }
                let start = index
                while index < size, buf[index] != 0 {
                    index += 1
                }
                let arg = buf.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "" }
                    return String(cString: base + start)
                }
                args.append(arg)
                index += 1
            }
            return args.isEmpty ? nil : args
        }
    #endif

    #if os(Linux)
        private static func linuxArguments(pid: Int32) -> [String]? {
            let url = URL(fileURLWithPath: "/proc/\(pid)/cmdline")
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            let args = data.split(separator: 0).compactMap { chunk -> String? in
                String(data: Data(chunk), encoding: .utf8)
            }
            return args.isEmpty ? nil : args
        }
    #endif

    #if os(Windows)
        private static func windowsExecutablePath(pid: Int32) -> String? {
            guard pid > 0 else { return nil }
            let handle = openWindowsProcess(pid, terminate: false)
            guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
            defer { CloseHandle(handle) }
            var buf = [WCHAR](repeating: 0, count: 32_768)
            var size = DWORD(buf.count)
            let ok = buf.withUnsafeMutableBufferPointer { ptr in
                QueryFullProcessImageNameW(handle, 0, ptr.baseAddress, &size)
            }
            guard ok, size > 0 else { return nil }
            return String(decoding: buf.prefix(Int(size)).map { UInt16($0) }, as: UTF16.self)
        }
    #endif

    private final class ExitFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var exited = false

        func mark() {
            lock.withLock { exited = true }
        }

        var isExited: Bool {
            lock.withLock { exited }
        }
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _data = Data()

        var data: Data {
            lock.withLock { _data }
        }

        func append(_ chunk: Data) {
            lock.withLock { _data.append(chunk) }
        }
    }
}
