import Crypto
import Foundation

/// A public key on the curve of Web Push (P-256), as it is written everywhere in the protocol: its 65 bytes in unpadded
/// base64url. Made of the decoded bytes, so that two ways to write one key are equal.
public struct PushPoint: Hashable, Sendable {
  public let text: String

  init?(_ text: String) {
    guard text.utf8.count <= 100, let bytes = Base64URL.decode(text), bytes.count == 65,
      (try? P256.KeyAgreement.PublicKey(x963Representation: bytes)) != nil
    else { return nil }
    self.text = Base64URL.encode(bytes)
  }

  init(_ key: P256.KeyAgreement.PublicKey) { text = Base64URL.encode(key.x963Representation) }
}

/// Base64 for addresses (RFC 4648, section 5), written without padding.
enum Base64URL {
  static func encode(_ data: some Sequence<UInt8>) -> String {
    Data(data).base64EncodedString()
      .replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
  }

  /// Nil for anything else, standard base64 among it.
  static func decode(_ text: String) -> Data? {
    guard text.utf8.allSatisfy({ isLetter($0) }) else { return nil }
    let padded = text.replacing("-", with: "+").replacing("_", with: "/")
    return Data(base64Encoded: padded + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
  }

  /// `count` random bytes, written like this.
  static func random(_ count: Int) -> String { encode(PushRandom.bytes(count)) }

  private static func isLetter(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
      true
    default: false
    }
  }
}

enum PushRandom {
  /// A new key is what swift-crypto makes of secure random bytes.
  static func bytes(_ count: Int) -> Data {
    SymmetricKey(size: SymmetricKeySize(bitCount: 8 * count)).withUnsafeBytes { Data($0) }
  }
}
