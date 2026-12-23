import Crypto
import NostrKit

/// Why a text was not encrypted. Like `DecryptionError` it carries nothing of the text or the key.
public enum EncryptionError: Error, Hashable, Sendable {
  /// The other key is no point on the curve.
  case invalidPublicKey
  /// Empty, which the format does not allow, or longer than this app reads.
  case invalidLength
}

extension SecretKey {
  /// `text` as a NIP-44 version 2 payload that only this key and `other` can read. Every call takes a fresh random
  /// nonce, so the same text never gives the same payload; a caller cannot choose it, because two texts under one nonce
  /// give both away.
  public func encryptNIP44(_ text: String, to other: PublicKey) throws(EncryptionError) -> String {
    guard let shared = try? sharedX(with: other) else { throw .invalidPublicKey }
    // A new key is what swift-crypto makes of secure random bytes.
    let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }
    return try NIP44.encrypt(text, conversationKey: NIP44.conversationKey(shared), nonce: nonce)
  }
}
