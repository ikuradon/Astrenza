/// Why bytes from the wire (or a string a user pasted) could not be decoded. Decoding never traps: every malformed
/// input ends in one of these.
public enum NostrDecodingError: Error, Hashable, Sendable {
  /// Not JSON, or JSON this codec refuses (see `JSONParser`).
  case invalidJSON(offset: Int, reason: String)
  /// Arrays or objects nested deeper than any Nostr message needs.
  case nestingTooDeep
  /// An object repeats a key; the codec refuses to guess which one counts.
  case duplicateKey(String)
  /// A field is missing.
  case missingField(String)
  /// A field has the wrong JSON type, or a value the protocol does not allow (bad hex, out of range).
  case invalidField(String)
  /// The message is not a JSON array whose first element is a string.
  case notAMessage
  /// A well-formed message of a type this codec does not know (kept so the caller can log it).
  case unknownMessageType(String)
  /// A filter has a key this codec does not know.
  case unknownFilterKey(String)
  /// A NIP-19 or NIP-21 string that could not be decoded.
  case invalidBech32(String)
}

/// Why a value could not be encoded for the wire.
public enum NostrEncodingError: Error, Hashable, Sendable {
  /// Subscription ids are non-empty and at most 64 characters (NIP-01).
  case invalidSubscriptionID(String)
  /// `REQ` and `COUNT` need at least one filter.
  case noFilters
  /// Tag filter keys are a single ASCII letter (NIP-01).
  case invalidTagFilterKey(String)
  /// NIP-77 messages are lowercase hex of whole bytes.
  case invalidHexPayload
  /// A NIP-19 entity field does not fit its TLV encoding (a relay URL over 255 bytes, for example).
  case invalidEntity(String)
}
