import Crypto
import Foundation
import NostrKit

enum PushHash {
  static func hex(_ bytes: some Sequence<UInt8>) -> String { Hex.encode(SHA256.hash(data: Data(bytes))) }
}

/// The bridge's word to a push server that a handle belongs to an account (NIP-WP, "Bridges"). In its second version
/// the bridge signs a hash, and never hears whose phone it is.
struct PushProof: Hashable, Sendable {
  let bridgeKey: String
  let expiresAt: Int64
  let signature: String
  /// For the push server alone: with it the bridge could find out who it was.
  let blind: String?

  /// Nil when the answer holds none.
  init?(_ json: PushJSON?, blind: String?) {
    guard let key = json?["pubkey"]?.text, Hex.isLowercase(key, byteCount: 32),
      let signature = json?["sig"]?.text, Hex.isLowercase(signature, byteCount: 64),
      let expiresAt = json?["expires_at"]?.number
    else { return nil }
    (bridgeKey, self.signature, self.expiresAt, self.blind) = (key, signature, expiresAt, blind)
  }

  var json: PushJSON {
    var members: [String: PushJSON] = [
      "pubkey": .text(bridgeKey), "expires_at": .number(expiresAt), "sig": .text(signature),
    ]
    if let blind { members["blind"] = .text(blind) }
    return .object(members)
  }

  /// A new one for each proof, so that no two can be told to be of one person.
  static func newBlind() -> String { Hex.encode(PushRandom.bytes(32)) }

  /// What the bridge is given in the account's place.
  static func recipientHash(of account: PublicKey, blind: String) -> String {
    PushHash.hex((Hex.decode(blind) ?? []) + (Hex.decode(account.hex) ?? []))
  }
}

extension PushProof: CustomStringConvertible, CustomReflectable {
  var description: String { "PushProof(hidden)" }
  var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
