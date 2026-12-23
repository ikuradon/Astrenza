import Crypto
import CryptoExtras
import Foundation
import NostrCrypto
import NostrKit

/// How a request to a wallet is encrypted, by the names NIP-47 gives. The answer says by its form which one it is in.
public enum WalletCipher: String, Hashable, Sendable {
  case nip44 = "nip44_v2"
  case nip04

  /// `text` for the wallet. Every call takes fresh randomness.
  package func encrypt(_ text: String, with key: SecretKey, to wallet: PublicKey) throws -> String {
    switch self {
    case .nip44: try key.encryptNIP44(text, to: wallet)
    case .nip04: try Self.encryptNIP04(text, with: key, to: wallet)
    }
  }

  /// NIP-04: AES-256-CBC under the unhashed shared x, without authentication. The app writes it here and nowhere else,
  /// for wallets that know nothing newer (decision 0006): what it says of a payment stands in the wallet's own signed
  /// event, and the key encrypts nothing but this connection's messages.
  private static func encryptNIP04(_ text: String, with key: SecretKey, to wallet: PublicKey) throws -> String {
    let iv = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    let sealed = try AES._CBC.encrypt(
      Data(text.utf8), using: try key.sharedX(with: wallet), iv: try AES._CBC.IV(ivBytes: iv))
    return "\(sealed.base64EncodedString())?iv=\(iv.base64EncodedString())"
  }
}

/// What a wallet says of itself to everybody (kind 13194): what it can do, and how it wants to be asked.
public struct WalletAnnouncement: Hashable, Sendable {
  public let methods: Set<String>
  /// The better one of those the wallet reads; nil when this app writes none of them.
  public let cipher: WalletCipher?
  let createdAt: Int64

  init(_ event: Event) {
    methods = Set(event.content.split(whereSeparator: \.isWhitespace).map(String.init))
    // Without the tag the wallet is one of the first, which knew only NIP-04.
    let offered = event.tags(named: "encryption").first.map { tag in
      tag.fields.dropFirst().flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
    }
    cipher = [WalletCipher.nip44, .nip04].first { (offered ?? ["nip04"]).contains($0.rawValue) }
    createdAt = event.createdAt
  }
}
