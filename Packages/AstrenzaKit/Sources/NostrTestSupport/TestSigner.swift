import Crypto
import NostrCrypto
import NostrKit
import P256K

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  /// A BIP-340 signer over throwaway keys for synthetic test fixtures (decision 0002, R12). Package tests, and the
  /// app's test bundles (`AstrenzaTests`, `AstrenzaUITests`) through the debug harness (`DebugTimelineWorld`) only:
  /// never linked by the app target, never offered for a real account, and compiled empty in a Release build. Its key
  /// is in a keychain only while the simulator test of the key store runs (`AccountKeyStoreTests`).
  ///
  /// The secret key is SHA-256 of `"astrenza-test-key:" + label` (hashed again in the negligible case that it is not a
  /// valid scalar), so a label names the same key in every run and in every tool that follows this rule (the nostr-tools
  /// fixtures and the scrub check use it too). Signatures use all-zero auxiliary randomness, so they are deterministic.
  public struct TestSigner: Sendable {
    public static let seedPrefix = "astrenza-test-key:"

    public let label: String
    public let publicKey: PublicKey
    /// The secret scalar; throwaway, derived from the label.
    private let secretKey: [UInt8]

    public init(label: String) {
      var seed = Array(Crypto.SHA256.hash(data: Array((Self.seedPrefix + label).utf8)))
      var key: P256K.Schnorr.PrivateKey?
      while key == nil {
        key = try? P256K.Schnorr.PrivateKey(dataRepresentation: seed)
        if key == nil { seed = Array(Crypto.SHA256.hash(data: seed)) }
      }
      guard let key, let publicKey = PublicKey(bytes: Array(key.xonly.dataRepresentation)) else {
        preconditionFailure("x-only public keys are 32 bytes")
      }
      self.label = label
      secretKey = Array(key.dataRepresentation)
      self.publicKey = publicKey
    }

    /// The same throwaway key as the app keeps an account's.
    public var accountKey: SecretKey {
      guard let key = SecretKey(bytes: secretKey) else { preconditionFailure("the label's key is a valid scalar") }
      return key
    }

    /// A signed event with the right id. Its `rawJSON` is written by `Event.init(id:pubkey:...)`.
    public func sign(createdAt: Int64, kind: Int, tags: [Tag] = [], content: String) -> Event {
      let id = EventVerifier.id(pubkey: publicKey, createdAt: createdAt, kind: kind, tags: tags, content: content)
      return Event(
        id: id, pubkey: publicKey, createdAt: createdAt, kind: kind, tags: tags, content: content,
        sig: signature(of: id))
    }

    /// The signature of an event id, for tests that build events by hand (for example with a tampered field).
    public func signature(of id: EventID) -> Signature {
      let bytes = (try? Self.sign(message: id.bytes, secretKey: secretKey, auxRand: Self.zeroAux)) ?? []
      guard let signature = Signature(bytes: bytes) else { preconditionFailure("BIP-340 signatures are 64 bytes") }
      return signature
    }

    private static let zeroAux = [UInt8](repeating: 0, count: 32)

    /// BIP-340 signing of a message of any length with explicit auxiliary randomness (used against the BIP-340
    /// signing vectors).
    public static func sign(message: [UInt8], secretKey: [UInt8], auxRand: [UInt8]) throws -> [UInt8] {
      let key = try P256K.Schnorr.PrivateKey(dataRepresentation: secretKey)
      return Array(try key.signature(customMessage: message, auxiliaryRand: auxRand).dataRepresentation)
    }

    /// The x-only public key of a secret key.
    public static func publicKey(secretKey: [UInt8]) throws -> [UInt8] {
      Array(try P256K.Schnorr.PrivateKey(dataRepresentation: secretKey).xonly.dataRepresentation)
    }
  }
#endif
