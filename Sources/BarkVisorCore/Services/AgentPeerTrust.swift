import Foundation
import X509

/// Who a certificate on the agent plane belongs to, from everything this Device
/// recorded while pairing.
///
/// ``DeviceTrust`` covers this Device's own Home CA and its pins. A Device that joined
/// a Home also has to recognize that Home after the Home reissues its own certificate:
/// the pin names the certificate from pairing day, so the reissued one is matched
/// against the Home CA stored in the pairing receipt.
public enum AgentPeerTrust {
    public static func evaluate(
        leaf: Certificate,
        homeCAPEM: String,
        pins: [PeerPin],
        dataDir: URL,
        now: Date = Date(),
    ) -> DeviceTrust.Decision {
        let decision = DeviceTrust.evaluate(leaf: leaf, homeCAPEM: homeCAPEM, pins: pins, now: now)
        guard decision == .rejected(.untrusted),
              let receipt = try? PairingService.loadReceipt(dataDir: dataDir),
              case let .accepted(hostId, _) = DeviceTrust.evaluate(
                  leaf: leaf,
                  homeCAPEM: receipt.caCertificatePEM,
                  pins: [],
                  now: now,
              ),
              // That CA also signs the Home's other members, which stay strangers here.
              hostId.caseInsensitiveCompare(receipt.peerHostId) == .orderedSame
        else {
            return decision
        }
        return .accepted(hostId: hostId, source: .pairedHomeCA)
    }
}
