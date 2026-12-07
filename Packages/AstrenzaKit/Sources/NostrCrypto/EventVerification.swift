import Crypto
import NostrKit

/// The outcome of verifying one event.
public enum EventVerificationResult: Hashable, Sendable {
  case valid
  /// The `id` field is not the SHA-256 of the event's NIP-01 serialization (nor, for an event with unlisted control
  /// characters, of its `JSON.stringify` serialization). `computed` is the NIP-01 id.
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

  /// The id the event's fields hash to under NIP-01, whatever its `id` field says. Strict: only the seven NIP-01
  /// escapes, every other byte verbatim. This is the id to give events built here; `jsonStringifyID(of:)` is only a
  /// second candidate when verifying.
  public static func computedID(of event: Event) -> EventID {
    hash(event.canonicalSerialization)
  }

  /// The id under the `JSON.stringify` serialization (unlisted control characters as lowercase `\u00XX`), which
  /// nostr-tools and other implementations sign. Nil when the event has no such character, because the two forms
  /// are then the same bytes. Decision 0003, "Event ids".
  public static func jsonStringifyID(of event: Event) -> EventID? {
    event.containsUnlistedControlCharacters ? hash(event.jsonStringifySerialization) : nil
  }

  /// Recomputes the id from the NIP-01 serialization and compares it with `id`, then checks the signature of the id
  /// by `pubkey`. When the NIP-01 id differs and the event contains control characters outside the NIP-01 escapes,
  /// the `JSON.stringify` id is accepted as a second candidate (decision 0003, "Event ids"); the signature must still
  /// verify over the one `id` the event carries.
  public static func verify(_ event: Event) -> EventVerificationResult {
    let computed = computedID(of: event)
    guard computed == event.id || jsonStringifyID(of: event) == event.id else {
      return .idMismatch(computed: computed)
    }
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
