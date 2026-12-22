import Foundation
import Testing
@testable import BarkVisor
@testable import BarkVisorCore

/// Certificates that no fingerprint on record covers: the one a member paired on an
/// older release presents, and the one a Home issues to itself every year.
struct ReissuedCertificateTests {
    /// State an older release leaves behind: the Home pinned the certificate the member
    /// brought to pairing, never the one it issued, and kept no ledger.
    private func pairedOnOlderRelease() async throws -> RenewalFixtures.RenewalFixture {
        let fixture = try await RenewalFixtures.renewalFixture(fresh: true)
        for (dir, localId) in [(fixture.issuerDir, fixture.issuerId), (fixture.joinerDir, fixture.joinerId)] {
            try FileManager.default.removeItem(at: HomeMembershipAuthority.ledgerURL(in: dir))
            if localId == fixture.issuerId {
                try PeerPinStore(dataDir: dir).set(
                    hostId: fixture.joinerId, fingerprints: [fixture.joiner.deviceFingerprint],
                )
            }
            try HomeMembershipAuthority.migrateExistingHome(dataDir: dir, localHostId: localId)
        }
        return fixture
    }

    private func withServer(
        _ material: HomeCertificateMaterial,
        dataDir: URL,
        hostId: String,
        presenting pem: String? = nil,
        _ body: (Int) async throws -> Void,
    ) async throws {
        let server = AgentTLSServer(
            material: material,
            pins: PeerPinStore(dataDir: dataDir),
            presentationCertificatePEM: pem,
            hostname: "127.0.0.1",
            port: 0,
            dataDir: dataDir,
            hostId: hostId,
        )
        try await server.start()
        do {
            try await body(#require(server.boundPort))
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private func whoami(_ client: AgentMTLSClient, port: Int) async throws -> Int {
        try await client.send(
            HomeDeviceProxyRequest(
                method: "GET",
                url: #require(URL(string: "https://127.0.0.1:\(port)/api/agent/whoami")),
            ),
        ).status
    }

    private func cleanUp(_ fixture: RenewalFixtures.RenewalFixture) {
        try? FileManager.default.removeItem(at: fixture.issuerDir)
        try? FileManager.default.removeItem(at: fixture.joinerDir)
    }

    // MARK: - A member paired on an older release

    @Test func `a member paired on an older release reaches its Home and renews`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        let receipt = try #require(try PairingService.loadReceipt(dataDir: fixture.joinerDir))
        try await withServer(fixture.issuer, dataDir: fixture.issuerDir, hostId: fixture.issuerId) { port in
            try DeviceRegistry(dataDir: fixture.joinerDir).upsert(
                hostId: fixture.issuerId,
                fingerprint: fixture.issuer.deviceFingerprint,
                agentHost: "127.0.0.1",
                agentPort: port,
            )
            let client = RenewalFixtures.memberClient(material: fixture.joiner, receipt: receipt)
            #expect(try await whoami(client, port: port) == 200)

            let authority = HomeMembershipAuthority(dataDir: fixture.issuerDir)
            let admitted = [fixture.joiner.deviceFingerprint, receipt.issuedFingerprint]
            #expect(try authority.memberFingerprints(hostId: fixture.joinerId) == admitted)
            #expect(
                try PeerPinStore(dataDir: fixture.issuerDir).fingerprints(forHostId: fixture.joinerId)
                    == admitted,
            )

            let outcome = await HomeCertificateRenewalClient.renew(
                dataDir: fixture.joinerDir, hostId: fixture.joinerId, client: client,
            )
            let renewed = try #require(outcome.renewedFingerprint)
            #expect(try authority.memberFingerprints(hostId: fixture.joinerId) == admitted + [renewed])
        }
    }

    @Test func `the exception for an older pairing closes after the first certificate`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        let authority = HomeMembershipAuthority(dataDir: fixture.issuerDir)
        try authority.recordReissuedCertificate(
            hostId: fixture.joinerId,
            fingerprint: fixture.issued.issuedFingerprint,
            source: .homeCA,
        )
        #expect(
            authority.authorizeCertificate(
                hostId: fixture.joinerId, fingerprint: "another", source: .homeCA,
            ) != .allow,
        )
    }

    @Test func `only an older pairing gets the exception`() async throws {
        // Paired with a ledger: every certificate the Home issues is listed.
        let current = try await RenewalFixtures.renewalFixture(fresh: true)
        defer { cleanUp(current) }
        #expect(
            HomeMembershipAuthority(dataDir: current.issuerDir).authorizeCertificate(
                hostId: current.joinerId, fingerprint: "another", source: .homeCA,
            ) != .allow,
        )

        let older = try await pairedOnOlderRelease()
        defer { cleanUp(older) }
        let authority = HomeMembershipAuthority(dataDir: older.issuerDir)
        let issued = older.issued.issuedFingerprint
        // Without a verified issuer the fingerprint has to be on record.
        #expect(authority.authorizeCertificate(hostId: older.joinerId, fingerprint: issued) != .allow)

        try authority.rotateDeviceKey(hostId: older.joinerId, newFingerprint: "rotated")
        #expect(
            authority.authorizeCertificate(
                hostId: older.joinerId, fingerprint: issued, source: .homeCA,
            ) != .allow,
        )
    }

    @Test func `a removed member from an older pairing stays out`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        let receipt = try #require(try PairingService.loadReceipt(dataDir: fixture.joinerDir))
        try HomeMembershipAuthority(dataDir: fixture.issuerDir).removeMember(
            hostId: fixture.joinerId, localHostId: fixture.issuerId,
        )
        try await withServer(fixture.issuer, dataDir: fixture.issuerDir, hostId: fixture.issuerId) { port in
            let client = RenewalFixtures.memberClient(material: fixture.joiner, receipt: receipt)
            await #expect(throws: (any Error).self) { try await whoami(client, port: port) }
        }
    }

    // MARK: - The Home's own certificate

    /// The Home replaces its certificate 30 days before it expires, so this is what a
    /// member sees eleven months after the Home was set up.
    @Test func `a member keeps accepting its Home after the Home reissues its certificate`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        let reissued = try reissue(fixture.issuer, hostId: fixture.issuerId, dataDir: fixture.issuerDir)
        #expect(reissued.fingerprint != fixture.issuer.deviceFingerprint)
        let receipt = try #require(try PairingService.loadReceipt(dataDir: fixture.joinerDir))

        try await withServer(
            fixture.joiner,
            dataDir: fixture.joinerDir,
            hostId: fixture.joinerId,
            presenting: receipt.issuedCertificatePEM,
        ) { port in
            let home = AgentMTLSClient(
                material: fixture.issuer, presentationCertificatePEM: reissued.certificatePEM,
            )
            #expect(try await whoami(home, port: port) == 200)
            #expect(
                try HomeMembershipAuthority(dataDir: fixture.joinerDir)
                    .memberFingerprints(hostId: fixture.issuerId)
                    == [fixture.issuer.deviceFingerprint, reissued.fingerprint],
            )
            #expect(try await whoami(home, port: port) == 200)
        }
    }

    @Test func `the Home's CA vouches for the Home and for nobody else`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        // Another member of the same Home, signed by the same CA.
        let sibling = try HomeCAService.loadOrCreate(
            dataDir: RenewalFixtures.isolatedDir("sibling"), hostId: "sibling",
        )
        let siblingCertificate = try HomeCAService.issueDeviceCert(
            hostId: "sibling",
            csrPEM: HomeCAService.makeDeviceCSR(hostId: "sibling", keyPEM: sibling.deviceKeyPEM),
            material: fixture.issuer,
        )
        // A stranger's own CA claiming to be the Home.
        let impostorDir = try RenewalFixtures.isolatedDir("impostor")
        defer { try? FileManager.default.removeItem(at: impostorDir) }
        let impostor = try HomeCAService.loadOrCreate(dataDir: impostorDir, hostId: fixture.issuerId)

        try await withServer(fixture.joiner, dataDir: fixture.joinerDir, hostId: fixture.joinerId) { port in
            for (material, pem) in [
                (sibling, siblingCertificate.certificatePEM),
                (impostor, impostor.deviceCertificatePEM),
            ] {
                let client = AgentMTLSClient(
                    material: material,
                    presentationCertificatePEM: pem,
                    trustCertificatePEMs: [fixture.joiner.caCertificatePEM],
                )
                await #expect(throws: (any Error).self) { try await whoami(client, port: port) }
            }
        }
    }

    @Test func `a member that removed its Home refuses the reissued certificate`() async throws {
        let fixture = try await pairedOnOlderRelease()
        defer { cleanUp(fixture) }
        let authority = HomeMembershipAuthority(dataDir: fixture.joinerDir)
        try authority.removeMember(hostId: fixture.issuerId, localHostId: fixture.joinerId)
        #expect(
            authority.authorizeCertificate(
                hostId: fixture.issuerId, fingerprint: "reissued", source: .pairedHomeCA,
            ) != .allow,
        )
    }

    private func reissue(
        _ material: HomeCertificateMaterial, hostId: String, dataDir: URL,
    ) throws -> IssuedDeviceCertificate {
        try HomeCAService.issueDeviceCert(
            hostId: hostId,
            csrPEM: HomeCAService.makeDeviceCSR(hostId: hostId, keyPEM: material.deviceKeyPEM),
            material: material,
        )
    }
}
