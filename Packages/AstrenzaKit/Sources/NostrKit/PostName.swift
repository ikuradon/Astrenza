/// What a post names another post by: the id of its event, or the address of an article (NIP-23), which stays the same
/// when its author changes the article. Quote cards, their look-up and a post's page go by it.
///
/// No other address is one: nothing in the app draws a list or a live stream, so those stay links to a web page.
public enum PostName: Hashable, Comparable, Sendable {
  case id(EventID)
  case address(EventCoordinate)

  /// Nil for the address of anything but an article.
  public init?(_ address: EventCoordinate) {
    guard address.kind == PostKinds.article else { return nil }
    self = .address(address)
  }

  /// As a tag names it: the id, or `kind:key:d`.
  public var tagValue: String {
    switch self {
    case .id(let id): id.hex
    case .address(let address): address.description
    }
  }

  /// From `tagValue`; nil for the address of anything but an article.
  public init?(tagValue: String) {
    if let id = EventID(hex: tagValue) {
      self = .id(id)
    } else if let address = EventCoordinate(tagValue) {
      self.init(address)
    } else {
      return nil
    }
  }

  public var id: EventID? { if case .id(let id) = self { id } else { nil } }
  public var address: EventCoordinate? { if case .address(let address) = self { address } else { nil } }

  /// Ids first. By the bytes, as two addresses are told apart.
  public static func < (lhs: PostName, rhs: PostName) -> Bool {
    switch (lhs, rhs) {
    case (.id(let lhs), .id(let rhs)): lhs < rhs
    case (.id, .address): true
    case (.address, .id): false
    case (.address(let lhs), .address(let rhs)): lhs.description.utf8.lexicographicallyPrecedes(rhs.description.utf8)
    }
  }
}

extension QuoteReference {
  /// The post it quotes, when the app can show one there.
  public var post: PostName? {
    switch self {
    case .event(let id, _, _): .id(id)
    case .address(let address, _): PostName(address)
    }
  }

  /// Where that may be found.
  public var hints: NoteHints {
    switch self {
    case .event(_, let relay, let author): NoteHints(explicit: relay.map { [$0] } ?? [], author: author)
    case .address(let address, let relay): NoteHints(explicit: relay.map { [$0] } ?? [], author: address.pubkey)
    }
  }
}

extension NIP19Entity {
  /// The post it names; nil for a person and for the address of what is no article.
  public var post: PostName? {
    switch self {
    case .note(let id): .id(id)
    case .nevent(let pointer): .id(pointer.id)
    case .naddr(let pointer): PostName(pointer.coordinate)
    case .npub, .nprofile: nil
    }
  }

  /// Where that may be found, as far as the entity says.
  public var postHints: NoteHints {
    switch self {
    case .nevent(let pointer): NoteHints(explicit: pointer.relays, author: pointer.author)
    case .naddr(let pointer): NoteHints(explicit: pointer.relays, author: pointer.coordinate.pubkey)
    case .note, .npub, .nprofile: NoteHints()
    }
  }
}

extension Repost {
  /// The post it repeats. An article's is its address: the id it names is that of the version of then.
  public var post: PostName? { address.flatMap(PostName.init) ?? target.map { .id($0.id) } }
}

extension Event {
  /// The address of an addressable event: its first `d` tag, as relays and the store read it. Nil for any other kind.
  public var address: EventCoordinate? {
    guard kindClass == .addressable else { return nil }
    return EventCoordinate(kind: kind, pubkey: pubkey, identifier: tags.first { $0.name == "d" }?.value ?? "")
  }

  /// The address of an article, by which posts name it.
  public var articleAddress: EventCoordinate? { kind == PostKinds.article ? address : nil }

  /// What names it for good: an article's address, which its next version has too.
  public var lastingName: PostName { articleAddress.map(PostName.address) ?? .id(id) }

  /// This is a deletion by the event's author (NIP-09) that names it: by its id, or by its address, which counts for
  /// every version up to the deletion's own time.
  public func deletes(_ event: Event) -> Bool {
    guard kind == 5, pubkey == event.pubkey else { return false }
    let address = createdAt >= event.createdAt ? event.address?.description : nil
    return tags.contains { tag in
      tag.name == "e" && tag.value == event.id.hex || address != nil && tag.name == "a" && tag.value == address
    }
  }
}
