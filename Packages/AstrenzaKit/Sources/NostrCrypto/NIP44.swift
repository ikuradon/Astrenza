import Crypto
import CryptoExtras
import Foundation

/// NIP-44 version 2. `SecretKey.encryptNIP44(_:to:)` and `SecretKey.decrypt(_:from:)` are the ways in; the steps are
/// visible in the package for the tests, which check them against the published vectors.
package enum NIP44 {
  package struct MessageKeys {
    package let cipher: SymmetricKey
    package let nonce: [UInt8]
    package let mac: SymmetricKey
  }

  package static let version: UInt8 = 2
  /// Texts of this many bytes and more have their length in four bytes after two zeros, shorter ones in two.
  package static let extendedLength = 65_536
  /// The longest text encrypted, in bytes: what `SecretKey.maximumPayloadLength` can hold, so this app reads all it
  /// writes.
  package static let maximumTextLength = 1_048_576
  private static let nonceCount = 32
  private static let macCount = 32

  /// The same for every message between two keys.
  package static func conversationKey(_ sharedX: SymmetricKey) -> SymmetricKey {
    SymmetricKey(data: HKDF<Crypto.SHA256>.extract(inputKeyMaterial: sharedX, salt: Array("nip44-v2".utf8)))
  }

  package static func messageKeys(_ conversationKey: SymmetricKey, nonce: some DataProtocol) -> MessageKeys {
    HKDF<Crypto.SHA256>.expand(pseudoRandomKey: conversationKey, info: nonce, outputByteCount: 76).withUnsafeBytes {
      MessageKeys(
        cipher: SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0[..<32])), nonce: Array($0[32..<44]),
        mac: SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0[44...])))
    }
  }

  /// How many bytes a text of `length` bytes takes with its padding, without the length in front.
  package static func paddedLength(_ length: Int) -> Int {
    guard length > 32 else { return 32 }
    let nextPower = 1 << (Int.bitWidth - (length - 1).leadingZeroBitCount)
    let chunk = max(32, nextPower / 8)
    return chunk * ((length - 1) / chunk + 1)
  }

  /// `nonce` has 32 random bytes that are used once. Only the published vectors choose them: everybody else comes
  /// through `SecretKey.encryptNIP44(_:to:)`.
  package static func encrypt(
    _ text: String, conversationKey: SymmetricKey, nonce: [UInt8]
  ) throws(EncryptionError) -> String {
    let text = Array(text.utf8)
    precondition(nonce.count == nonceCount, "a NIP-44 nonce has 32 bytes")
    guard (1...maximumTextLength).contains(text.count) else { throw .invalidLength }
    let keys = messageKeys(conversationKey, nonce: nonce)
    guard let stream = try? Insecure.ChaCha20CTR.Nonce(data: keys.nonce),
      let ciphertext = try? Insecure.ChaCha20CTR.encrypt(pad(text), using: keys.cipher, nonce: stream)
    else { throw .invalidLength }
    let mac = HMAC<Crypto.SHA256>.authenticationCode(for: nonce + ciphertext, using: keys.mac)
    return Data([version] + nonce + ciphertext + mac).base64EncodedString()
  }

  /// The bytes of a payload of this format, whoever it is for.
  static func bytes(of payload: String) throws(DecryptionError) -> [UInt8] {
    guard payload.utf8.first != UInt8(ascii: "#") else { throw .unsupportedVersion }
    guard (132...SecretKey.maximumPayloadLength).contains(payload.utf8.count) else { throw .invalidLength }
    guard let data = Data(base64Encoded: payload) else { throw .invalidBase64 }
    let bytes = [UInt8](data)
    guard bytes.count >= 99 else { throw .invalidLength }
    guard bytes[0] == version else { throw .unsupportedVersion }
    return bytes
  }

  static func decrypt(_ payload: String, conversationKey: SymmetricKey) throws(DecryptionError) -> String {
    let bytes = try bytes(of: payload)
    let (authenticated, mac) = (bytes[1..<(bytes.count - macCount)], bytes.suffix(macCount))
    let keys = messageKeys(conversationKey, nonce: authenticated.prefix(nonceCount))
    // Compared in constant time, and before anything is decrypted.
    guard HMAC<Crypto.SHA256>.isValidAuthenticationCode(mac, authenticating: authenticated, using: keys.mac)
    else { throw .invalidMAC }
    guard let nonce = try? Insecure.ChaCha20CTR.Nonce(data: keys.nonce),
      let padded = try? Insecure.ChaCha20CTR.encrypt(
        authenticated.dropFirst(nonceCount), using: keys.cipher, nonce: nonce)
    else { throw .invalidLength }
    return try unpad([UInt8](padded))
  }

  /// The text behind its length, and zeros up to the padded length.
  private static func pad(_ text: [UInt8]) -> [UInt8] {
    let length = withUnsafeBytes(of: UInt32(text.count).bigEndian, Array.init)
    let prefix = text.count < extendedLength ? Array(length.suffix(2)) : [0, 0] + length
    return prefix + text + [UInt8](repeating: 0, count: paddedLength(text.count) - text.count)
  }

  private static func unpad(_ padded: [UInt8]) throws(DecryptionError) -> String {
    var (prefix, length) = (2, Int(padded[0]) << 8 | Int(padded[1]))
    if length == 0 {
      (prefix, length) = (6, padded[2..<6].reduce(0) { $0 << 8 | Int($1) })
      guard length >= extendedLength else { throw .invalidPadding }
    }
    guard padded.count == prefix + paddedLength(length) else { throw .invalidPadding }
    guard let text = String(validating: padded[prefix..<(prefix + length)], as: UTF8.self) else { throw .invalidText }
    return text
  }
}
