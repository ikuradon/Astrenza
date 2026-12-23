import Crypto
import NostrKit
import P256K

/// An account's private key: a valid secp256k1 scalar, the only type that holds one, and only while something is signed,
/// decrypted or saved.
///
/// There is no way out of it: no `Codable`, no text form, no bytes outside this package, and printed, dumped or
/// mirrored it says only that it is a key. Its bytes are zeroed when it is freed; the text it was read from and the
/// copies made by the decoder, by the Keychain and for decrypting are ordinary memory.
public struct SecretKey: @unchecked Sendable {
  // Unchecked because P256K declares its Schnorr key without `Sendable`; it is an immutable value.
  private let key: P256K.Schnorr.PrivateKey
  public let publicKey: PublicKey

  /// Reads an `nsec` (NIP-19), and nothing else: no hex, no `nostr:`, no space around it. Nil when it is not one or
  /// holds no valid key, without saying why, so that no error can carry the text.
  public init?(nsec: String) {
    guard let (prefix, data) = Bech32.decode(nsec), prefix == "nsec" else { return nil }
    self.init(bytes: data)
  }

  /// Nil unless `bytes` are 32 and a number from 1 to the curve's order minus 1. In the package only, for the Keychain
  /// and the test signer.
  package init?(bytes: [UInt8]) {
    guard bytes.count == 32, let key = try? P256K.Schnorr.PrivateKey(dataRepresentation: bytes),
      let publicKey = PublicKey(bytes: Array(key.xonly.dataRepresentation))
    else { return nil }
    self.key = key
    self.publicKey = publicKey
  }

  /// A new key for a wrap that says nothing of its sender (NIP-59). It is kept nowhere: once dropped, nobody can sign with
  /// it again.
  public static func oneTime() -> SecretKey { random() }

  /// A new key from the system's secure random bytes, also for a connection to a remote signer. In the package only: the
  /// app makes no account.
  package static func random() -> SecretKey {
    while true {
      // A new key is what swift-crypto makes of secure random bytes. All but about one in 2^128 are a valid scalar.
      if let key = SecretKey(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }) { return key }
    }
  }

  /// The scalar, for the Keychain and for decrypting. In the package only: the app cannot read it.
  package var bytes: [UInt8] { Array(key.dataRepresentation) }

  /// The event `draft` becomes under this key: its NIP-01 id and a BIP-340 signature of it, with fresh auxiliary
  /// randomness.
  public func sign(_ draft: EventDraft) throws -> Event {
    let id = draft.id(by: publicKey)
    let signature = try key.signature(message: id.bytes)
    guard let sig = Signature(bytes: Array(signature.dataRepresentation)) else {
      preconditionFailure("BIP-340 signatures are 64 bytes")
    }
    return Event(
      id: id, pubkey: publicKey, createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: draft.content,
      sig: sig)
  }
}

extension SecretKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "SecretKey(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
