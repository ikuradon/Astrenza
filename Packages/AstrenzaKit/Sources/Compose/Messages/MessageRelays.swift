import NostrCrypto
import NostrKit
import SyncCore

/// The relays the account takes direct messages on (kind 10050, NIP-17) as the user edits them, like `OwnRelays`. None
/// has a use of its own: each is for all of it.
public enum MessageRelays {
  /// The most relays the app adds up to: whoever writes to the account sends every message to each of them.
  public static let limit = 3

  public static func relays(in list: Event?) -> [RelayListEntry] {
    var seen: Set<String> = []
    return (list.map(RelayLists.messageRelays(in:)) ?? []).map { RelayListEntry(url: $0, read: true, write: true) }
      .filter { seen.insert(OwnRelays.key($0)).inserted }
  }

  /// What a first list begins with: the relays the account reads from, by its kind 10002.
  public static func suggested(from list: Event?) -> [RelayListEntry] {
    guard let list else { return [] }
    return MessageRoutes.readRelays(of: list.pubkey, lists: [list]).prefix(limit).map {
      RelayListEntry(url: $0.string, read: true, write: true)
    }
  }

  /// Why these relays are not saved: nobody could write to the account.
  public static func problem(with relays: [RelayListEntry]) -> ComposeRefusal? {
    relays.contains(where: OwnRelays.isUsable) ? nil : .noMessageRelay
  }
}

extension EventDraft {
  /// The account's list of relays for messages with those the user added and removed: nil when that changes nothing.
  /// `newest`: the newest one, which the new one replaces as a whole, so its other tags and its content stay as they
  /// are, also a relay another app added after `shown`, what the user began with.
  public static func messageRelayList(
    _ newest: Event?, edited: [RelayListEntry], from shown: [RelayListEntry], createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft? {
    let removed = Set(shown.map(OwnRelays.key)).subtracting(edited.map(OwnRelays.key))
    var tags = (newest?.tags ?? []).filter { tag in
      guard tag.name == "relay", let url = tag.value else { return true }
      return !removed.contains(OwnRelays.key(RelayListEntry(url: url, read: true, write: true)))
    }
    var listed = Set(MessageRelays.relays(in: newest).map(OwnRelays.key)).subtracting(removed)
    let known = Set(shown.map(OwnRelays.key))
    for entry in edited where !known.contains(OwnRelays.key(entry)) && listed.insert(OwnRelays.key(entry)).inserted {
      tags.append(["relay", entry.url])
    }
    guard tags != newest?.tags ?? [] else { return nil }
    let relays = tags.filter { $0.name == "relay" }.compactMap(\.value)
    if let problem = MessageRelays.problem(with: relays.map { RelayListEntry(url: $0, read: true, write: true) }) {
      throw problem
    }
    return EventDraft(
      kind: RelayLists.messageRelayKind, content: newest?.content ?? "", tags: tags,
      createdAt: time(createdAt, after: newest))
  }
}
