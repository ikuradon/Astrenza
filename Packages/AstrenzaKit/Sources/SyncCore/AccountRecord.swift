import NostrKit

/// What an account says of itself, by event kind. Each is replaced as a whole by the next one, so the app changes only
/// the newest (spec, "Writing").
public enum AccountRecord: Int, Hashable, Sendable {
  case profile = 0
  case follows = 3
  /// The posts it pinned to its profile (NIP-51).
  case pins = 10_001
  /// The posts it bookmarked (NIP-51).
  case bookmarks = 10_003
  case relays = 10_002
  /// Its custom emoji, and the sets of them it chose (NIP-51).
  case emoji = 10_030
  /// Where it takes direct messages (NIP-17).
  case messageRelays = 10_050
}
