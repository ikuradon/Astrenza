import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import SignerCore

/// A connection to the user's own wallet (Nostr Wallet Connect, NIP-47): the key this app asks it with, the wallet's
/// own key, and the relays both meet on.
///
/// Whoever has the key can spend what the wallet allows it. It has a way out for the Keychain only, and says nothing of
/// itself when it is printed, dumped or mirrored (`SecretKey`).
public struct WalletConnection: Sendable {
  public enum Refusal: Error, Hashable, Sendable {
    /// Not `nostr+walletconnect://` with a public key and a secret.
    case notAnAddress
    /// It names no relay this app may use.
    case noRelay
  }

  /// The wallet's key for this connection.
  public let wallet: PublicKey
  let clientKey: SecretKey
  public let relays: [RelayURL]
  /// What the wallet calls itself.
  public var name: String?

  /// Longer texts are no address.
  private static let maximumLength = 4096

  /// Reads the address a wallet gives its user. The refusal carries nothing of the text, which holds the secret.
  public init(_ text: String) throws(Refusal) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.utf8.count <= Self.maximumLength, let components = URLComponents(string: text),
      components.scheme?.lowercased() == "nostr+walletconnect",
      let wallet = components.host.flatMap({ PublicKey(hex: $0.lowercased()) })
    else { throw .notAnAddress }
    let items = components.queryItems ?? []
    let secrets = items.filter { $0.name == "secret" }
    guard secrets.count == 1, let secret = secrets[0].value.flatMap({ Hex.decode($0.lowercased()) }),
      let clientKey = SecretKey(bytes: secret), clientKey.publicKey != wallet
    else { throw .notAnAddress }
    relays = SignerRelays.usable(items.filter { $0.name == "relay" }.compactMap(\.value))
    guard !relays.isEmpty else { throw .noRelay }
    (self.wallet, self.clientKey) = (wallet, clientKey)
  }

  private struct Stored: Codable {
    let key: String
    let wallet: String
    let relays: [String]
    let name: String?
  }

  /// For the Keychain only, and in the package only: it holds the secret.
  package var stored: Data {
    let stored = Stored(
      key: Hex.encode(clientKey.bytes), wallet: wallet.hex, relays: relays.map(\.string), name: name)
    guard let data = try? JSONEncoder().encode(stored) else { preconditionFailure("strings always encode") }
    return data
  }

  /// Nil when `stored` is none, or names no relay that may be used.
  package init?(stored data: Data) {
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
      let clientKey = Hex.decode(stored.key).flatMap({ SecretKey(bytes: $0) }),
      let wallet = PublicKey(hex: stored.wallet)
    else { return nil }
    let relays = SignerRelays.usable(stored.relays)
    guard !relays.isEmpty else { return nil }
    (self.clientKey, self.wallet, self.relays, name) = (clientKey, wallet, relays, stored.name)
  }
}
