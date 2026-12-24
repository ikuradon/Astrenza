import Foundation
import NostrCrypto
import NostrKit
import RelayCore

/// An account's connection to a remote signer (NIP-46), as it is kept: the key this app talks to the signer with, which
/// is made for this one connection and signs no post, the signer's own key, and the relays both meet on.
public struct SignerConnection: Sendable {
  public let clientKey: SecretKey
  /// The signer's own key. The account's is another, and is kept with the connection by whoever stores it.
  public let signer: PublicKey
  public var relays: [RelayURL]

  public init(clientKey: SecretKey, signer: PublicKey, relays: [RelayURL]) {
    self.clientKey = clientKey
    self.signer = signer
    self.relays = relays
  }

  private struct Stored: Codable {
    let key: String
    let signer: String
    let relays: [String]
  }

  /// For the Keychain only, and in the package only: it holds the client key.
  package var stored: Data {
    let stored = Stored(key: Hex.encode(clientKey.bytes), signer: signer.hex, relays: relays.map(\.string))
    guard let data = try? JSONEncoder().encode(stored) else { preconditionFailure("strings always encode") }
    return data
  }

  /// Nil when `stored` is none, or names no relay that may be used.
  package init?(stored data: Data) {
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
      let clientKey = Hex.decode(stored.key).flatMap({ SecretKey(bytes: $0) }),
      let signer = PublicKey(hex: stored.signer)
    else { return nil }
    let relays = SignerRelays.usable(stored.relays, orOnThisDevice: true)
    guard !relays.isEmpty else { return nil }
    self.init(clientKey: clientKey, signer: signer, relays: relays)
  }
}
