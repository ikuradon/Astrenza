import Crypto
import NostrKit

enum Digest {
  /// SHA-256, in hex.
  static func sha256(_ bytes: some Collection<UInt8>) -> String { Hex.encode(SHA256.hash(data: Array(bytes))) }
}
