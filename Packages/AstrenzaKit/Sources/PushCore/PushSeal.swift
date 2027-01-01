import Crypto
import Foundation

/// Opens what a push server encrypted for this phone (RFC 8291 over RFC 8188, the coding `aes128gcm`).
extension PushKeys {
  /// Apple takes 4,096 bytes for all of a push.
  static let longestBody = 4_096
  private static let pointLength = 65

  /// Nil when `body` is not for these keys, was changed or cut, or is no such message. It is always a single record.
  func open(_ body: Data) -> Data? {
    // A salt, the length of a record, the length of the sender's key, and that key.
    let head = 16 + 4 + 1 + Self.pointLength
    // At the least the mark of the end and the seal.
    guard body.count <= Self.longestBody, body.count >= head + 1 + 16 else { return nil }
    let bytes = Data(body)
    let length = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
    guard length >= 18, bytes.count - head <= length, bytes[20] == UInt8(Self.pointLength),
      let sender = try? P256.KeyAgreement.PublicKey(x963Representation: bytes[21..<head]),
      let shared = try? pair.sharedSecretFromKeyAgreement(with: sender)
    else { return nil }
    let info = Data("WebPush: info\0".utf8) + pair.publicKey.x963Representation + sender.x963Representation
    let material = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: secret, sharedInfo: info, outputByteCount: 32)
    func derived(_ purpose: String, _ count: Int) -> SymmetricKey {
      HKDF<SHA256>.deriveKey(
        inputKeyMaterial: material, salt: bytes[0..<16], info: Data("Content-Encoding: \(purpose)\0".utf8),
        outputByteCount: count)
    }
    let nonce = derived("nonce", 12).withUnsafeBytes { Data($0) }
    guard let nonce = try? AES.GCM.Nonce(data: nonce),
      let box = try? AES.GCM.SealedBox(
        nonce: nonce, ciphertext: bytes[head..<(bytes.count - 16)], tag: bytes.suffix(16)),
      let padded = try? AES.GCM.open(box, using: derived("aes128gcm", 16)),
      // Zeros fill it up behind the mark of a last record.
      let end = padded.lastIndex(where: { $0 != 0 }), padded[end] == 2
    else { return nil }
    return Data(padded[padded.startIndex..<end])
  }
}
