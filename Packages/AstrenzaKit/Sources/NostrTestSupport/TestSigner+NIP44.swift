import Crypto
import CryptoExtras
import Foundation
import NostrCrypto

#if DEBUG
  // The app reads what an account encrypted to itself and never writes it (decision 0006), so what the tests read is
  // encrypted here. `NIP44Tests` checks it against the published payloads.
  extension TestSigner {
    /// `text` as another client leaves it in the private part of the signer's own list: NIP-44 version 2, to its own
    /// key. The nonce is always the same.
    public func encryptedToSelf(_ text: String) throws -> String {
      let conversationKey = NIP44.conversationKey(try accountKey.sharedX(with: publicKey))
      return try Self.nip44Payload(text, conversationKey: conversationKey, nonce: [UInt8](repeating: 1, count: 32))
    }

    /// The NIP-44 version 2 payload of `text`, which must not be empty.
    public static func nip44Payload(_ text: String, conversationKey: SymmetricKey, nonce: [UInt8]) throws -> String {
      let text = Array(text.utf8)
      let length = UInt32(text.count).bytes
      let prefix = text.count < NIP44.extendedLength ? Array(length.suffix(2)) : [0, 0] + length
      let padding = [UInt8](repeating: 0, count: NIP44.paddedLength(text.count) - text.count)
      let keys = NIP44.messageKeys(conversationKey, nonce: nonce)
      let ciphertext = try Insecure.ChaCha20CTR.encrypt(
        prefix + text + padding, using: keys.cipher, nonce: .init(data: keys.nonce))
      let mac = HMAC<Crypto.SHA256>.authenticationCode(for: nonce + ciphertext, using: keys.mac)
      return Data([NIP44.version] + nonce + ciphertext + mac).base64EncodedString()
    }
  }

  extension UInt32 {
    fileprivate var bytes: [UInt8] { withUnsafeBytes(of: bigEndian, Array.init) }
  }
#endif
