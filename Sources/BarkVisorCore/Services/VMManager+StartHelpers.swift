import Crypto
import Foundation
import GRDB
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Canonical owner of per-VM Unix socket paths under `Config.socketDir`.
///
/// Filenames are byte-stable (`{shortID}-{suffix}.sock`) so reconnect/adoption
/// keeps working. Prefer this type over string surgery on `-qmp.sock` paths.
public struct VMSockets: Sendable {
    public let workloadID: String
    /// Path segment prefix, see ``endpointToken(vmID:)``. Sockets of a process
    /// started by an older release carry the first 12 characters of the ID instead.
    public let shortID: String
    public let vnc: URL
    public let serial: URL
    public let qmp: URL
    public let event: URL
    public let guestAgent: URL
    /// Legacy HMP monitor socket (no longer created; still removed on cleanup).
    public let monitor: URL

    /// All known socket URLs for this VM (including legacy monitor).
    public var all: [URL] {
        [vnc, serial, qmp, event, guestAgent, monitor]
    }

    /// 32 hex characters that identify exactly one Workload ID.
    ///
    /// A generated ID is already unique, so its own digits are used. Any other
    /// accepted ID may differ from another one only by case or punctuation, and
    /// may be longer than a socket path allows, so it is hashed as written.
    public static func endpointToken(vmID: String) -> String {
        if let uuid = UUID(uuidString: vmID), uuid.uuidString == vmID {
            return vmID.replacingOccurrences(of: "-", with: "").lowercased()
        }
        let digest = SHA256.hash(data: Data(vmID.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func legacyToken(vmID: String) -> String {
        String(vmID.prefix(12))
    }

    public init(vmID: String) {
        let shortID = Self.endpointToken(vmID: vmID)
        self.workloadID = vmID
        self.shortID = shortID
        vnc = Config.socketDir.appendingPathComponent("\(shortID)-vnc.sock")
        serial = Config.socketDir.appendingPathComponent("\(shortID)-ser.sock")
        qmp = Config.socketDir.appendingPathComponent("\(shortID)-qmp.sock")
        event = Config.socketDir.appendingPathComponent("\(shortID)-evt.sock")
        guestAgent = Config.socketDir.appendingPathComponent("\(shortID)-ga.sock")
        monitor = Config.socketDir.appendingPathComponent("\(shortID)-mon.sock")
    }

    /// Reconstruct sockets from a QMP socket path (`…/{shortID}-qmp.sock`).
    public init?(qmpSocketPath: String) {
        let name = URL(fileURLWithPath: qmpSocketPath).lastPathComponent
        guard name.hasSuffix("-qmp.sock") else { return nil }
        let shortID = String(name.dropLast("-qmp.sock".count))
        guard !shortID.isEmpty else { return nil }
        self.workloadID = shortID
        self.shortID = shortID
        let dir = URL(fileURLWithPath: qmpSocketPath).deletingLastPathComponent()
        vnc = dir.appendingPathComponent("\(shortID)-vnc.sock")
        serial = dir.appendingPathComponent("\(shortID)-ser.sock")
        qmp = dir.appendingPathComponent("\(shortID)-qmp.sock")
        event = dir.appendingPathComponent("\(shortID)-evt.sock")
        guestAgent = dir.appendingPathComponent("\(shortID)-ga.sock")
        monitor = dir.appendingPathComponent("\(shortID)-mon.sock")
    }

    public func removeStale() {
        for url in all {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Whether these names belong to `workloadID`, under the current scheme or
    /// the one older releases used for a process that is still running.
    public func owned(by workloadID: String) -> Bool {
        if self.workloadID == workloadID { return true }
        return shortID == Self.endpointToken(vmID: workloadID)
            || shortID == Self.legacyToken(vmID: workloadID)
    }

    /// Whether these are sockets BarkVisor names itself, as opposed to a path
    /// that a process outside the socket directory chose.
    var isManaged: Bool {
        qmp.deletingLastPathComponent().standardizedFileURL.path == Config.socketDir.standardizedFileURL.path
            || shortID.count == 12
    }

    public func setOwnerOnlyPermissions() {
        // Only sockets that QEMU creates at launch (monitor is legacy / unused).
        for sockPath in [vnc.path, serial.path, qmp.path, event.path, guestAgent.path] {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: sockPath,
            )
        }
    }
}

extension VMManager {
    // MARK: - Bridge Validation

    func validateBridgeIfNeeded(network: Network?) async throws -> String? {
        guard let network, network.mode == "bridged" else { return nil }

        let iface = network.bridge ?? {
            #if os(macOS)
                "en0"
            #else
                "br0"
            #endif
        }()

        try NetworkCapability.requireBridgedInterface(iface)

        #if os(Linux)
            // QEMU `-netdev bridge` only needs a live host bridge + qemu-bridge-helper ACL.
            return nil
        #else
            do {
                return try QEMUBuilder.resolveSocketVmnetSocketPath(bridgeInterface: iface)
            } catch {
                throw BarkVisorError.bridgeNotReady(
                    "socket_vmnet is not running for \(iface). "
                        + SocketVmnetDiscovery.installHint + ".",
                )
            }
        #endif
    }

    // MARK: - swtpm

    func startSwtpmIfNeeded(
        launch: QEMULaunchConfig, vmID: String, vmName: String,
        unixIOSupported: Bool = QEMUBuilder.swtpmUnixIOSupported(),
    ) async throws -> Process? {
        guard let swtpmExe = launch.swtpmExecutable,
              let swtpmArgs = launch.swtpmArguments
        else {
            return nil
        }
        guard unixIOSupported else {
            throw BarkVisorError.badRequest(PlatformQEMU.swtpmUnixIOUnavailableMessage)
        }

        let tpmProc = Process()
        let tpmLaunch = WorkloadPrivilegeDrop.apply(executable: swtpmExe, arguments: swtpmArgs)
        tpmProc.executableURL = tpmLaunch.executable
        tpmProc.arguments = tpmLaunch.arguments
        if tpmLaunch.dropped {
            Log.vm.info(
                "swtpm privilege drop: \(tpmLaunch.reason)",
                vm: vmID,
            )
        }
        tpmProc.standardOutput = FileHandle.nullDevice
        let swtpmStderrPipe = Pipe()
        tpmProc.standardError = swtpmStderrPipe
        try tpmProc.run()

        let swtpmVmId = vmID
        swtpmStderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let line = String(data: data, encoding: .utf8)?.trimmingCharacters(
                in: .whitespacesAndNewlines,
            ), !line.isEmpty {
                let lower = line.lowercased()
                if lower.contains("error") || lower.contains("fatal") || lower.contains("failed") {
                    Log.vm.error("swtpm: \(line)", vm: swtpmVmId)
                }
            }
        }
        if let swtpmSock = launch.swtpmStateDir?.appendingPathComponent("swtpm.sock") {
            let ready = await Self.waitForSocket(swtpmSock, process: tpmProc)
            guard ready, tpmProc.isRunning else {
                let msg = tpmProc.isRunning
                    ? "swtpm socket did not appear at \(swtpmSock.path) within 10s"
                    : "swtpm exited before creating \(swtpmSock.path)"
                Log.vm.error("swtpm failed to start: \(msg)", vm: vmID)
                throw BarkVisorError.processSpawnFailed(msg)
            }
        }
        Log.vm.info("swtpm started for VM \(vmName)", vm: vmID)
        return tpmProc
    }

    static func waitForSocket(
        _ url: URL, process: Process, pollCount: Int = 100, pollNanos: UInt32 = 100_000,
    ) async -> Bool {
        await Task.detached(priority: .utility) {
            for _ in 0 ..< pollCount {
                if FileManager.default.fileExists(atPath: url.path) { return true }
                if !processStillRunning(process) { return false }
                usleep(pollNanos)
            }
            return processStillRunning(process) && FileManager.default.fileExists(atPath: url.path)
        }.value
    }

    private static func processStillRunning(_ process: Process) -> Bool {
        let pid = process.processIdentifier
        guard pid > 0 else { return false }
        #if os(Windows)
            return process.isRunning
        #else
            if kill(pid, 0) == 0 { return true }
            return errno == EPERM
        #endif
    }

    // MARK: - Host port forwards

    /// Ensure NAT `hostfwd` host ports can be bound. QEMU fails with a cryptic
    /// "Could not set up host forwarding rule" when the port is already taken
    /// (another VM or orphaned qemu-system still holding it).
    static func assertHostPortsAvailable(for vm: VM) throws {
        let rules = vm.decodedPortForwards
        guard !rules.isEmpty else { return }
        for rule in rules {
            try QEMUBuilder.validatePort(rule.hostPort)
            try QEMUBuilder.validateProtocol(rule.protocol)
            if !PortRegistry.probeListen(port: rule.hostPort, proto: rule.protocol) {
                throw BarkVisorError.portInUse(
                    "Host port \(rule.hostPort) is already in use "
                        + "(often another VM with the same port forward, e.g. Home Assistant 8123). "
                        + "Stop the other VM or change this VM's host port.",
                )
            }
        }
    }

    // MARK: - Logging

    func logLaunchCommand(
        launch: QEMULaunchConfig, network: Network?, vmName: String, vmID: String,
    ) {
        let fullCommand = ([launch.executable.path] + launch.arguments)
            .map { $0.contains(" ") ? "\"\($0)\"" : $0 }
            .joined(separator: " ")
        let netInfo =
            if let net = network {
                "mode=\(net.mode), bridge=\(net.bridge ?? "none")"
            } else {
                "none (NAT)"
            }
        Log.vm.info("Starting VM \(vmName): \(launch.executable.path)", vm: vmID)
        Log.vm.info("Launch command: \(fullCommand)", vm: vmID)
        Log.vm.info("Network: \(netInfo)", vm: vmID)
    }

    // MARK: - QEMU Process

    func configureQEMUProcess(
        launch: QEMULaunchConfig, vmID: String,
    ) -> (Process, Pipe, Pipe, String?) {
        let process = Process()
        let dropped = WorkloadPrivilegeDrop.apply(
            executable: launch.executable,
            arguments: launch.arguments,
        )
        process.executableURL = dropped.executable
        process.arguments = dropped.arguments
        if dropped.dropped {
            Log.vm.info("QEMU privilege drop: \(dropped.reason)", vm: vmID)
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // Set termination handler BEFORE run() to avoid race window
        // where early process exit could be missed
        let vmIDCopy = vmID
        process.terminationHandler = { [weak self] proc in
            Task { [weak self] in
                await self?.handleTermination(
                    vmID: vmIDCopy,
                    status: proc.terminationStatus,
                    pid: proc.processIdentifier,
                )
            }
        }

        return (process, stdoutPipe, stderrPipe, dropped.dropped ? dropped.user : nil)
    }

    // MARK: - Socket Readiness

    func waitForQMPSocket(
        process: Process, qmpSock: URL, stderrPipe: Pipe, stdoutPipe: Pipe, vmID: String,
    ) async throws {
        // Poll for QMP socket readiness (up to 5s) instead of fixed sleep
        let qmpReady = await Task.detached(priority: .utility) {
            for _ in 0 ..< 50 { // 50 × 100ms = 5s
                if FileManager.default.fileExists(atPath: qmpSock.path) { return true }
                if !process.isRunning { return false }
                usleep(100_000) // 100ms
            }
            return process.isRunning
        }.value

        guard qmpReady, process.isRunning else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "unknown error"
            // Close pipes explicitly since readabilityHandlers haven't been set yet
            stdoutPipe.fileHandleForReading.closeFile()
            stderrPipe.fileHandleForReading.closeFile()
            let fullMsg = "QEMU exited with status \(process.terminationStatus): \(errMsg)"
            Log.vm.error("VM failed to start: \(fullMsg)", vm: vmID)
            throw BarkVisorError.processSpawnFailed(fullMsg)
        }
    }

    func waitForVNCAndSerialSockets(
        process: Process, vncSock: URL, serialSock: URL, vmID: String,
    ) async throws {
        // Wait for VNC and serial sockets to be created by QEMU (up to 5s)
        let socketsReady = await Task.detached(priority: .utility) {
            for _ in 0 ..< 50 { // 50 × 100ms = 5s
                let vncExists = FileManager.default.fileExists(atPath: vncSock.path)
                let serialExists = FileManager.default.fileExists(atPath: serialSock.path)
                if vncExists, serialExists { return true }
                if !process.isRunning { return false }
                usleep(100_000) // 100ms
            }
            return process.isRunning
        }.value

        guard socketsReady, process.isRunning else {
            let fullMsg =
                "QEMU exited before VNC/serial sockets were ready (status \(process.terminationStatus))"
            Log.vm.error("VM failed to start: \(fullMsg)", vm: vmID)
            throw BarkVisorError.processSpawnFailed(fullMsg)
        }
    }

    // MARK: - Pipe Handlers

    func attachPipeHandlers(stdoutPipe: Pipe, stderrPipe: Pipe, vmID: String) {
        // Drain QEMU stdout (discard) and stderr (log errors only)
        let logVmId = vmID
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(
                in: .whitespacesAndNewlines,
            ), !text.isEmpty {
                // Suppress harmless macOS libusb warnings during USB passthrough
                if text.contains("libusb_kernel_driver_active")
                    || text.contains("libusb_detach_kernel_driver") {
                    return
                }
                Log.vm.error("QEMU: \(text)", vm: logVmId)
            }
        }
    }

    // MARK: - swtpm Cleanup

    func cleanupFailedSwtpm(_ swtpmProc: Process?, vmID: String) {
        guard let swtpmProc, swtpmProc.isRunning else { return }

        let swtpmPid = swtpmProc.processIdentifier
        swtpmProc.terminate()
        // Escalate to SIGKILL if swtpm doesn't exit promptly
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if swtpmProc.isRunning {
                kill(swtpmPid, SIGKILL)
            }
        }
        Log.vm.info(
            "Terminated orphaned swtpm (PID \(swtpmPid)) after QEMU start failure for VM \(vmID)",
            vm: vmID,
        )
    }
}
