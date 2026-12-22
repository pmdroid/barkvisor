import Foundation
import GRDB
import Testing
@testable import BarkVisorCore

struct ComposeProjectIdentityTests {
    private static let generatedID = "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"

    @Test func `generated IDs keep the project name existing Apps already run under`() {
        #expect(
            ComposeRuntime.composeProjectName(id: Self.generatedID)
                == "barkvisor-0a1b2c3d4e5f4a6b8c7d9e0f1a2b3c4d",
        )
    }

    @Test func `IDs that differ by case or punctuation do not share a project`() {
        let ids = [
            "app-a", "appa", "AppA", "app_a", "app.a",
            Self.generatedID,
            Self.generatedID.replacingOccurrences(of: "-", with: ""),
        ]
        #expect(Set(ids.map(ComposeRuntime.composeProjectName(id:))).count == ids.count)
    }

    /// Compose refuses anything else, and the App then never starts.
    @Test func `every accepted ID gives a name Compose accepts`() throws {
        let ids = ["AppA", "web.server_01", "-leading", "Größe", String(repeating: "x", count: 128), Self.generatedID]
        for id in ids {
            try validateVMID(id)
            let name = ComposeRuntime.composeProjectName(id: id)
            #expect(name.wholeMatch(of: /[a-z0-9][a-z0-9_-]*/) != nil, "\(name)")
            #expect(name.count <= 63)
        }
    }

    @Test func `a new App cannot take the project or directory of an existing one`() async throws {
        let db = try DatabaseQueue()
        try AppDatabase.makeMigrator().migrate(db)
        try await db.write { db in
            // Name an earlier release recorded for the ID "app-a".
            try insertApplication(id: "app-a", project: "barkvisor-appa", db: db)

            #expect(throws: BarkVisorError.self) {
                try ComposeRuntime.requireUnclaimedProject(id: "other", project: "barkvisor-appa", db: db)
            }
            for id in ["app-a", "App-A"] {
                #expect(throws: BarkVisorError.self) {
                    try ComposeRuntime.requireUnclaimedProject(
                        id: id, project: ComposeRuntime.composeProjectName(id: id), db: db,
                    )
                }
            }

            let generated = ComposeRuntime.composeProjectName(id: Self.generatedID)
            try insertApplication(id: Self.generatedID, project: generated, db: db)
            #expect(throws: BarkVisorError.self) {
                try ComposeRuntime.requireUnclaimedProject(
                    id: Self.generatedID.lowercased(), project: generated, db: db,
                )
            }
            for id in ["appa", "app_a", UUID().uuidString] {
                try ComposeRuntime.requireUnclaimedProject(
                    id: id, project: ComposeRuntime.composeProjectName(id: id), db: db,
                )
            }
        }
    }

    private func insertApplication(id: String, project: String, db: Database) throws {
        try VM(
            id: id,
            name: id,
            vmType: WorkloadSpec.applicationGuestType,
            state: "running",
            cpuCount: 1,
            memoryMb: 256,
            bootDiskId: nil,
            kind: WorkloadSpec.kindApplication,
            composeYaml: "services: {}\n",
            composeProject: project,
            networkId: nil,
            cloudInitPath: nil,
            description: nil,
            bootOrder: nil,
            displayResolution: nil,
            additionalDiskIds: nil,
            uefi: false,
            tpmEnabled: false,
            macAddress: nil,
            sharedPaths: nil,
            portForwards: nil,
            autoCreated: false,
            pendingChanges: false,
            createdAt: "2026-01-01T00:00:00Z",
            updatedAt: "2026-01-01T00:00:00Z",
        ).insert(db)
    }
}
