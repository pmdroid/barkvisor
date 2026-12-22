import BarkVisorCore
import NIOSSL
import Vapor
import X509

struct MTLSPeerKey: StorageKey {
    typealias Value = AgentPeerIdentity
}

struct MTLSPeerCertificateKey: StorageKey {
    typealias Value = String
}

extension Vapor.Request {
    var mtlsPeer: AgentPeerIdentity? {
        get { storage[MTLSPeerKey.self] }
        set { storage[MTLSPeerKey.self] = newValue }
    }

    var mtlsPeerCertificatePEM: String? {
        get { storage[MTLSPeerCertificateKey.self] }
        set { storage[MTLSPeerCertificateKey.self] = newValue }
    }
}

/// Rejects agent-plane requests that survived TLS without a trusted client cert.
///
/// The handshake already requires a cert (NIOSSL mTLS). This middleware
/// extracts the leaf, re-checks Home CA / pairwise pins, and stashes the
/// peer identity for handlers.
struct MTLSMiddleware: AsyncMiddleware {
    let homeCAPEM: String
    let pins: PeerPinStore

    func respond(to request: Vapor.Request, chainingTo next: any AsyncResponder) async throws
        -> Vapor.Response {
        guard let chain = request.peerCertificateChain else {
            throw Abort(.unauthorized, reason: "Client certificate required")
        }
        let leaf = chain.leaf
        let pem: String
        do {
            pem = try leaf.serializeAsPEM().pemString
        } catch {
            throw Abort(.unauthorized, reason: "Unreadable client certificate")
        }
        let loadedPins: [PeerPin]
        do {
            loadedPins = try pins.load()
        } catch {
            throw Abort(.internalServerError, reason: "Peer pin store is corrupt")
        }
        let dataDir = pins.fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        switch AgentPeerTrust.evaluate(
            leaf: leaf,
            homeCAPEM: homeCAPEM,
            pins: loadedPins,
            dataDir: dataDir,
        ) {
        case let .accepted(hostId, source):
            let fingerprint = (try? DeviceTrust.fingerprint(pem: pem)) ?? ""
            let authority = HomeMembershipAuthority(dataDir: dataDir)
            let membership = authority.authorizeCertificate(
                hostId: hostId,
                fingerprint: fingerprint,
                source: source,
                localHostId: Config.hostId,
            )
            guard case .allow = membership else {
                throw Abort(.unauthorized, reason: "Home membership denied this Device")
            }
            // Handlers check membership again by fingerprint alone.
            try authority.recordReissuedCertificate(
                hostId: hostId,
                fingerprint: fingerprint,
                source: source,
                pins: pins,
            )
            request.mtlsPeerCertificatePEM = pem
            request.mtlsPeer = AgentPeerIdentity(
                hostId: hostId,
                fingerprint: fingerprint,
                trust: source.rawValue,
            )
            return try await next.respond(to: request)
        case let .rejected(reason):
            throw Abort(.unauthorized, reason: "Untrusted client certificate (\(reason.rawValue))")
        }
    }
}
