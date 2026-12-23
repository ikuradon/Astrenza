/// A reference to another event from an `e` tag.
public struct EventReference: Hashable, Sendable {
  public var id: EventID
  /// The recommended relay; nil when the tag has none or an empty string.
  public var relay: String?
  /// The referenced event's author when the tag names one.
  public var author: PublicKey?
  /// The NIP-10 marker (`root`, `reply`, or the deprecated `mention`) when present.
  public var marker: String?

  public init(id: EventID, relay: String? = nil, author: PublicKey? = nil, marker: String? = nil) {
    self.id = id
    self.relay = relay
    self.author = author
    self.marker = marker
  }

  static let markers: Set<String> = ["root", "reply", "mention"]

  /// Reads `["e", <id>, <relay>, <marker>, <pubkey>]` (NIP-10) and `["e", <id>, <relay>, <pubkey>]` (NIP-01): the
  /// fourth element is a marker when it is one of the known markers or empty (no marker, the author follows), an
  /// author when it is a public key.
  init?(eTag tag: Tag) {
    guard tag.name == "e", let value = tag.value, let id = EventID(hex: value) else { return nil }
    self.id = id
    relay = tag[2].flatMap { $0.isEmpty ? nil : $0 }
    if let fourth = tag[3], fourth.isEmpty || Self.markers.contains(fourth) {
      marker = fourth.isEmpty ? nil : fourth
      author = tag[4].flatMap(PublicKey.init(hex:))
    } else {
      marker = nil
      author = tag[3].flatMap(PublicKey.init(hex:))
    }
  }
}

/// The thread position of a note from its `e` tags (NIP-10): marked tags when any tag is marked `root` or `reply`,
/// otherwise the deprecated positional scheme over the unmarked tags. Tags with an invalid id are ignored.
public struct ThreadReferences: Hashable, Sendable {
  public var root: EventReference?
  /// The event this note replies to directly; equal to `root` for a direct reply to the root.
  public var reply: EventReference?
  /// Other referenced events that are not the root or the parent.
  public var mentions: [EventReference]

  public var isReply: Bool { reply != nil }

  public init(tags: [Tag]) {
    let references = tags.compactMap(EventReference.init(eTag:))
    if references.contains(where: { $0.marker == "root" || $0.marker == "reply" }) {
      root = references.first { $0.marker == "root" }
      reply = references.last { $0.marker == "reply" } ?? root
      mentions = references.filter { $0.marker != "root" && $0.marker != "reply" }
    } else {
      // Positional, over the tags without a marker only (NIP-10): one tag is the parent (and root); with more, the
      // first is the root, the last the parent and the ones between are mentions. `mention`-marked tags are
      // mentions wherever they are.
      let unmarked = references.filter { $0.marker == nil }
      let first = unmarked.indices.first
      let last = unmarked.indices.last
      root = unmarked.first
      reply = unmarked.last
      var unmarkedIndex = 0
      mentions = references.filter { reference in
        guard reference.marker == nil else { return true }
        defer { unmarkedIndex += 1 }
        return unmarkedIndex != first && unmarkedIndex != last
      }
    }
  }
}

/// A NIP-18 `q` tag: a quoted event, by id or by address.
public enum QuoteReference: Hashable, Sendable {
  case event(id: EventID, relay: String?, author: PublicKey?)
  case address(EventCoordinate, relay: String?)

  /// Reads `["q", <event id or address>, <relay>, <pubkey>]`; nil for any other tag or an unreadable value.
  public init?(tag: Tag) {
    guard tag.name == "q", let value = tag.value else { return nil }
    let relay = tag[2].flatMap { $0.isEmpty ? nil : $0 }
    if let id = EventID(hex: value) {
      self = .event(id: id, relay: relay, author: tag[3].flatMap(PublicKey.init(hex:)))
    } else if let coordinate = EventCoordinate(value) {
      self = .address(coordinate, relay: relay)
    } else {
      return nil
    }
  }
}

extension Event {
  /// NIP-10 thread references from the `e` tags.
  public var threadReferences: ThreadReferences { ThreadReferences(tags: tags) }

  /// The note this note answers and the start of its conversation (NIP-10). `nil` for a note that answers none: also one
  /// that quotes the note its only unmarked `e` tag names (a `q` tag names it too), which some clients write. The
  /// conversation is drawn and a reply's tags are written by this one rule, so a reply shows where it was written.
  public var replyReferences: (root: EventReference?, parent: EventReference)? {
    guard kind == 1 else { return nil }
    let references = threadReferences
    guard let parent = references.reply else { return nil }
    if parent.marker == nil {
      for case .event(let quoted, _, _) in quotes where quoted == parent.id { return nil }
    }
    return (references.root, parent)
  }

  /// NIP-18 quotes from the `q` tags.
  public var quotes: [QuoteReference] { tags.compactMap(QuoteReference.init(tag:)) }
}
