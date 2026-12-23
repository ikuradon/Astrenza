/// One relay of a relay list, as written: the URL text is not validated here (the router normalises and validates it).
public struct RelayListEntry: Hashable, Sendable {
  public let url: String
  public let read: Bool
  public let write: Bool

  public init(url: String, read: Bool, write: Bool) {
    self.url = url
    self.read = read
    self.write = write
  }
}

/// The relay lists a followed author can publish: the NIP-65 relay list (kind 10002) and the legacy relay map in the
/// content of a contact list (kind 3, NIP-02). Pure parsing; which list wins is the router's decision.
public enum RelayLists {
  public static let relayListKind = 10_002
  public static let contactListKind = 3
  /// Where a person takes direct messages (NIP-17).
  public static let messageRelayKind = 10_050

  /// The `relay` tags of a kind 10050, in its order. Other kinds have none.
  public static func messageRelays(in event: Event) -> [String] {
    event.kind == messageRelayKind ? event.tags(named: "relay").compactMap(\.value) : []
  }
  /// The relays an account searches on (NIP-51).
  public static let searchListKind = 10_007

  /// The `r` tags of a kind 10002 event: no marker means read and write, `read` or `write` one of them. A tag with
  /// another marker or without a URL is left out. Other kinds have no entries.
  public static func entries(relayList event: Event) -> [RelayListEntry] {
    event.kind == relayListKind ? event.tags.compactMap(entry) : []
  }

  /// What one tag of a kind 10002 says; nil when it is left out.
  public static func entry(_ tag: Tag) -> RelayListEntry? {
    guard tag.name == "r", let url = tag.value else { return nil }
    switch tag[2] {
    case nil: return RelayListEntry(url: url, read: true, write: true)
    case "read": return RelayListEntry(url: url, read: true, write: false)
    case "write": return RelayListEntry(url: url, read: false, write: true)
    default: return nil
    }
  }

  /// The URLs of a kind 10007 event's `relay` tags, as written. Its encrypted part is not read.
  public static func searchRelays(list event: Event) -> [String] {
    event.kind == searchListKind ? event.tags.filter { $0.name == "relay" }.compactMap(\.value) : []
  }

  /// The legacy relay map in a kind 3 event's content: `{"<url>": {"read": bool, "write": bool}, ...}`. A missing flag
  /// means true (read and write). Nil when the content is not one JSON object (empty, malformed, duplicate keys); an
  /// entry whose value is not an object, or whose flag is not a boolean, is left out. Entries keep the content's order.
  public static func legacyEntries(contactList event: Event) -> [RelayListEntry]? {
    guard event.kind == contactListKind,
      let node = try? JSONParser.parse(Array(event.content.utf8)), let members = node.objectValue
    else { return nil }
    return members.compactMap { member in
      guard let flags = member.value.objectValue else { return nil }
      var read = true
      var write = true
      for flag in flags {
        guard case .bool(let value) = flag.value.value else {
          if flag.key == "read" || flag.key == "write" { return nil }
          continue
        }
        if flag.key == "read" { read = value }
        if flag.key == "write" { write = value }
      }
      return RelayListEntry(url: member.key, read: read, write: write)
    }
  }

  /// The followed public keys of a kind 3 event: the values of its `p` tags that are valid keys, in tag order, each
  /// once.
  public static func follows(contactList event: Event) -> [PublicKey] {
    guard event.kind == contactListKind else { return [] }
    var seen: Set<PublicKey> = []
    return event.tags.compactMap { tag in
      guard tag.name == "p", let value = tag.value, let key = PublicKey(hex: value), seen.insert(key).inserted
      else { return nil }
      return key
    }
  }
}
