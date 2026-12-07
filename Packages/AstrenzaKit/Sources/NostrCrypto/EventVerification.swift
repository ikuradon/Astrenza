import Crypto
import NostrKit

/// The outcome of verifying one event.
public enum EventVerificationResult: Hashable, Sendable {
  case valid
  /// The `id` field is not the SHA-256 of the event's NIP-01 serialization.
  case idMismatch(computed: EventID)
  /// The id is right but the signature does not verify for `pubkey` (or `pubkey` is not a valid key).
  case invalidSignature

  public var isValid: Bool { self == .valid }
}

/// Event id computation and verification (NIP-01 with BIP-340).
public enum EventVerifier {
  /// SHA-256 of the NIP-01 serialization.
  public static func id(pubkey: PublicKey, createdAt: Int64, kind: Int, tags: [Tag], content: String) -> EventID {
    hash(Event.canonicalSerialization(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content))
  }

  /// The id the event's fields hash to, whatever its `id` field says.
  public static func computedID(of event: Event) -> EventID {
    hash(event.canonicalSerialization)
  }

  /// Recomputes the id from the canonical serialization and compares it with `id`, then checks the signature of the
  /// id by `pubkey`.
  public static func verify(_ event: Event) -> EventVerificationResult {
    let computed = computedID(of: event)
    guard computed == event.id else { return .idMismatch(computed: computed) }
    let valid = Schnorr.isValid(signature: event.sig.bytes, message: event.id.bytes, publicKey: event.pubkey.bytes)
    return valid ? .valid : .invalidSignature
  }

  /// Verifies each event in order; a pure function, so callers may split the array across tasks.
  public static func verify(_ events: [Event]) -> [EventVerificationResult] {
    events.map(verify)
  }

  private static func hash(_ bytes: [UInt8]) -> EventID {
    let digest = Crypto.SHA256.hash(data: bytes)
    guard let id = EventID(bytes: Array(digest)) else {
      preconditionFailure("SHA-256 digests are 32 bytes")
    }
    return id
  }
}

extension Event {
  /// `EventVerifier.verify(self)`.
  public func verify() -> EventVerificationResult {
    EventVerifier.verify(self)
  }
}
