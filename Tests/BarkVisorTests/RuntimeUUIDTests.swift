import Foundation
import Testing
@testable import BarkVisorCore

struct RuntimeUUIDTests {
    private static let generatedID = "11111111-1111-4111-8111-111111111111"

    @Test func `human readable ID maps to a stable QEMU UUID`() throws {
        // A fixed value, because a Workload keeps its identity across releases.
        #expect(QEMUBuilder.runtimeUUID("prod-vm") == "678A6215-C02A-8FF3-B3FF-F2832D7CB12B")
        #expect(QEMUBuilder.runtimeUUID(Self.generatedID) == Self.generatedID)
    }

    @Test func `different IDs get different UUIDs`() {
        // The last two swap characters that are 16 apart.
        let ids = ["prod-vm", "prod-vn", "Prod-vm", "a0123456789abcdefb", "b0123456789abcdefa"]
        #expect(Set(ids.map(QEMUBuilder.runtimeUUID)).count == ids.count)
    }

    @Test func `a running process is recognised by its UUID`() {
        let uuid = QEMUBuilder.runtimeUUID("prod-vm")
        #expect(decision(argvUUID: uuid, vmID: "prod-vm") == .adopt)
        #expect(decision(argvUUID: uuid.lowercased(), vmID: "prod-vm") == .adopt)
        #expect(decision(argvUUID: uuid, vmID: "other-vm") == .dropStalePidFile)
    }

    @Test func `a disk held by the same Workload is not reported as foreign`() {
        let entry: QEMUArgv.ProcessEntry = (
            pid: 42,
            arguments: [
                "qemu-system-x86_64", "-name", "prod", "-uuid", QEMUBuilder.runtimeUUID("prod-vm"),
                "-drive", "file=/disks/prod.qcow2,format=qcow2,if=virtio",
            ],
        )
        #expect(
            QEMUArgv.diskHolder(diskPaths: ["/disks/prod.qcow2"], vmID: "prod-vm", processes: [entry])
                == .selfProcess(pid: 42),
        )
    }

    private func decision(argvUUID: String, vmID: String) -> QEMUArgv.ReconnectAction {
        QEMUArgv.reconnectDecision(
            pidAlive: true, executableIsQEMU: true, argvUUID: argvUUID, vmID: vmID,
        )
    }
}
