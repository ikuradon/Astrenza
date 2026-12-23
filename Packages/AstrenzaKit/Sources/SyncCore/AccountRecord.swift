import NostrKit

/// What an account says of itself, by event kind. Each is replaced as a whole by the next one, so the app changes only
/// the newest (spec, "Writing").
public enum AccountRecord: Int, Hashable, Sendable {
  case profile = 0
  case follows = 3
  case relays = 10_002
  /// Where it takes direct messages (NIP-17).
  case messageRelays = 10_050
}
