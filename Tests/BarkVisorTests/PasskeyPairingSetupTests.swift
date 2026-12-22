import Foundation
import GRDB
import Testing
@testable import BarkVisorCore

struct PasskeyPairingSetupTests {
    @Test func `passkey-only identity closes setup after join persistence`() throws {
        try withIssuerAndJoiner { issuer, joiner in
            let admin = try #require(try PairingService.loadAdminUser(db: issuer))
            #expect(admin.passwordHash.isEmpty)
            let passkeys = try PairingService.loadPasskeys(userId: admin.id, db: issuer)
            #expect(try joiner.read { try User.hasProvisionedAdmin($0) } == false)
            try PairingService.upsertAdmin(admin, passkeys: passkeys, db: joiner, now: Date())
            #expect(try joiner.read { try User.hasProvisionedAdmin($0) })
        }
    }

    @Test func `every passkey of the admin is carried and nobody else's`() throws {
        try withIssuerAndJoiner { issuer, joiner in
            let admin = try #require(try PairingService.loadAdminUser(db: issuer))
            let passkeys = try PairingService.loadPasskeys(userId: admin.id, db: issuer)
            #expect(passkeys.map(\.credentialId) == ["cred-1", "cred-2"])
            // Pairing again replaces rather than duplicates.
            for _ in 0 ..< 2 {
                try PairingService.upsertAdmin(admin, passkeys: passkeys, db: joiner, now: Date())
            }
            let stored = try joiner.read { try PasskeyCredential.fetchAll($0) }
            #expect(Set(stored.map(\.credentialId)) == ["cred-1", "cred-2"])
            #expect(stored.allSatisfy { $0.userId == admin.id })
        }
    }

    @Test func `passkeys travel only inside the sealed envelope`() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let issuer = try HomeCAService.loadOrCreate(
            dataDir: root.appendingPathComponent("issuer"), hostId: "issuer",
        )
        let joiner = try HomeCAService.loadOrCreate(
            dataDir: root.appendingPathComponent("joiner"), hostId: "joiner",
        )
        let plain = PairingRedeemResponse(
            hostId: "issuer", deviceCertificatePEM: issuer.deviceCertificatePEM,
            deviceFingerprint: issuer.deviceFingerprint, caCertificatePEM: issuer.caCertificatePEM,
            caFingerprint: issuer.caFingerprint, issuedCertificatePEM: "", issuedFingerprint: "",
            agentPort: 7_778,
        )
        let sealed = try PairingService.attachIdentity(
            plain,
            input: PairingService.RedeemInput(
                dataDir: root, issuerHostId: "issuer",
                request: PairingRedeemRequest(
                    code: "code", hostId: "joiner", csrPEM: "",
                    deviceCertificatePEM: joiner.deviceCertificatePEM,
                    caCertificatePEM: joiner.caCertificatePEM, agentHost: nil,
                ),
                adminUser: PairingAdminUser(id: "admin-id", username: "admin", passwordHash: ""),
                passkeys: [Self.passkey],
            ),
            material: issuer,
            joinerCertificatePEM: joiner.deviceCertificatePEM,
        )
        #expect(sealed.passkeys == nil)
        #expect(try String(data: JSONEncoder().encode(sealed), encoding: .utf8)?.contains("cred-1") == false)

        let expected = PairingPayload(
            code: "code", host: "192.168.0.8", port: 7_777, agentPort: 7_778,
            hostId: "issuer", fingerprint: issuer.deviceFingerprint,
        )
        var opened = sealed
        try PairingService.unsealSharedIdentity(
            &opened, expected: expected, localHostId: "joiner", joinerDeviceKeyPEM: joiner.deviceKeyPEM,
        )
        #expect(opened.passkeys == [Self.passkey])

        var forged = plain
        forged.passkeys = [Self.passkey]
        #expect(throws: PairingError.self) {
            try PairingService.unsealSharedIdentity(
                &forged, expected: expected, localHostId: "joiner", joinerDeviceKeyPEM: joiner.deviceKeyPEM,
            )
        }
    }

    private static let passkey = PairingPasskey(
        id: "pk-1", credentialId: "cred-1", publicKey: Data("public-key".utf8), signCount: 3,
        name: "laptop", createdAt: "2026-01-01T00:00:00Z",
    )

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// The issuer has a passkey-only admin with two passkeys, and a second user with one.
    private func withIssuerAndJoiner(_ body: (DatabasePool, DatabasePool) throws -> Void) throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let issuer = try DatabasePool(path: root.appendingPathComponent("issuer.sqlite").path)
        let joiner = try DatabasePool(path: root.appendingPathComponent("joiner.sqlite").path)
        try AppDatabase.makeMigrator().migrate(issuer)
        try AppDatabase.makeMigrator().migrate(joiner)
        try issuer.write { db in
            for name in ["admin", "guest"] {
                try User(
                    id: "\(name)-id", username: name, password: "",
                    createdAt: "2026-01-01T00:00:00Z", role: name == "admin" ? "admin" : "inference",
                ).insert(db)
            }
            for (index, owner) in ["admin", "admin", "guest"].enumerated() {
                try PasskeyCredential(
                    id: "pk-\(index + 1)", userId: "\(owner)-id", credentialId: "cred-\(index + 1)",
                    publicKey: Data("public-key".utf8), signCount: 3, name: "key \(index + 1)",
                    createdAt: "2026-01-0\(index + 1)T00:00:00Z",
                ).insert(db)
            }
        }
        try body(issuer, joiner)
    }
}
