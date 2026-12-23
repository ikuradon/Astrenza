import Crypto
import CryptoExtras
import Foundation
import NostrKit
import P256K

/// Why an encrypted text stayed closed. It names the step that failed and carries nothing of the text, the key or the
/// payload, so it can be logged.
public enum DecryptionError: Error, Hashable, Sendable {
  /// The other key is no point on the curve.
  case invalidPublicKey
  /// Shorter or longer than the format allows, or than is read here.
  case invalidLength
  case invalidBase64
  /// A format this app does not know: another version byte, or the `#` that announces a later encoding.
  case unsupportedVersion
  /// Encrypted for another key, or changed since (NIP-44).
  case invalidMAC
  /// The padding does not fit the text's length. In NIP-04, which has no MAC, a wrong key mostly ends here too.
  case invalidPadding
  /// Not UTF-8.
  case invalidText
  /// A remote signer, which has the key, said that it cannot read it.
  case notReadByTheSigner
}

/// An encrypted text looked at without the key, for whoever asks a remote signer.
public enum EncryptedText {
  /// Throws what makes `payload` unreadable with any key, so that nobody is asked about it.
  public static func check(_ payload: String) throws(DecryptionError) {
    if payload.contains(NIP04.separator) { _ = try NIP04.parts(of: payload) } else { try checkNIP44(payload) }
  }

  /// The same for one that must be NIP-44: what a signer gives back as encrypted is sent on, and could be the plain
  /// text.
  public static func checkNIP44(_ payload: String) throws(DecryptionError) { _ = try NIP44.bytes(of: payload) }
}

extension SecretKey {
  /// The longest payload read, in characters: a NIP-44 text of `NIP44.maximumTextLength`, 1 MiB, a list of some 14,000
  /// people. NIP-44 allows 4 GB and leaves the limit to the reader.
  static let maximumPayloadLength = 1_398_196

  /// The text of `payload`, which this key and `other` share: NIP-44, or NIP-04 when it ends in `?iv=`. For what an
  /// account encrypted to itself, `other` is its own public key.
  public func decrypt(_ payload: String, from other: PublicKey) throws(DecryptionError) -> String {
    try payload.contains(NIP04.separator) ? decryptNIP04(payload, from: other) : decryptNIP44(payload, from: other)
  }

  /// The text of a NIP-44 version 2 payload.
  public func decryptNIP44(_ payload: String, from other: PublicKey) throws(DecryptionError) -> String {
    try NIP44.decrypt(payload, conversationKey: NIP44.conversationKey(sharedX(with: other)))
  }

  /// The text of a NIP-04 payload (`base64?iv=base64`), as older clients wrote it. It has no MAC: a changed payload can
  /// give a changed text, so trust it only out of an event whose signature was verified.
  public func decryptNIP04(_ payload: String, from other: PublicKey) throws(DecryptionError) -> String {
    try NIP04.decrypt(payload, key: sharedX(with: other))
  }

  /// The x coordinate of the point both keys share (ECDH), unhashed as both formats want it. Nostr's public keys are x
  /// coordinates themselves: of the two points that fit one, the even is taken, and the other gives the same result.
  package func sharedX(with other: PublicKey) throws(DecryptionError) -> SymmetricKey {
    guard let point = try? P256K.KeyAgreement.PublicKey(dataRepresentation: [0x02] + other.bytes),
      let scalar = try? P256K.KeyAgreement.PrivateKey(dataRepresentation: bytes)
    else { throw .invalidPublicKey }
    // libsecp256k1's compressed form: one byte for the sign of y, then x.
    return scalar.sharedSecretFromKeyAgreement(with: point, format: .compressed).withUnsafeBytes {
      SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0.dropFirst()))
    }
  }
}

/// NIP-04: AES-256-CBC under the unhashed shared x, without authentication.
package enum NIP04 {
  static let separator = "?iv="

  static func parts(of payload: String) throws(DecryptionError) -> (ciphertext: Data, iv: AES._CBC.IV) {
    guard payload.utf8.count <= SecretKey.maximumPayloadLength else { throw .invalidLength }
    let parts = payload.split(separator: separator, omittingEmptySubsequences: false)
    guard parts.count == 2, let ciphertext = Data(base64Encoded: String(parts[0])),
      let ivBytes = Data(base64Encoded: String(parts[1]))
    else { throw .invalidBase64 }
    guard !ciphertext.isEmpty, ciphertext.count.isMultiple(of: 16), let iv = try? AES._CBC.IV(ivBytes: ivBytes)
    else { throw .invalidLength }
    return (ciphertext, iv)
  }

  static func decrypt(_ payload: String, key: SymmetricKey) throws(DecryptionError) -> String {
    let (ciphertext, iv) = try parts(of: payload)
    guard let text = try? AES._CBC.decrypt(ciphertext, using: key, iv: iv) else { throw .invalidPadding }
    guard let text = String(validating: text, as: UTF8.self) else { throw .invalidText }
    return text
  }

  /// For the messages to a wallet that reads nothing newer (`WalletCipher`, decision 0006), and for tests of what older
  /// clients wrote. Direct messages are never written like this. `iv`: 16 bytes, fresh and random but in a test.
  package static func encrypt(_ text: String, key: SymmetricKey, iv: Data) throws(EncryptionError) -> String {
    guard let vector = try? AES._CBC.IV(ivBytes: iv),
      let ciphertext = try? AES._CBC.encrypt(Data(text.utf8), using: key, iv: vector)
    else { throw .invalidLength }
    return ciphertext.base64EncodedString() + separator + iv.base64EncodedString()
  }
}
