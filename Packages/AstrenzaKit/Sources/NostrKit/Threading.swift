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
    guard tag.name == "e" else { return nil }
    self.init(naming: tag)
  }

  /// The same of a tag with another name.
  init?(naming tag: Tag) {
    guard let value = tag.value, let id = EventID(hex: value) else { return nil }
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
/// otherwise the deprecated positional scheme over the unmarked tags. Beside a `root` marker and no `reply` one, the last
/// unmarked tag is the note answered: NIP-10 leaves that open, and clients that write it mean the parent. Tags with an
/// invalid id are ignored.
public struct ThreadReferences: Hashable, Sendable {
  public var root: EventReference?
  /// The event this note replies to directly; equal to `root` for a direct reply to the root.
  public var reply: EventReference?
  /// Other referenced events that are not the root or the parent.
  public var mentions: [EventReference]

  public var isReply: Bool { reply != nil }

  /// Of a comment (NIP-22): `E` names what everything is about, `e` what this one answers. An address or a web page it
  /// is about instead is no event to show.
  init(comment tags: [Tag]) {
    root = tags.lazy.filter { $0.name == "E" }.compactMap(EventReference.init(naming:)).first
    reply = tags.lazy.compactMap(EventReference.init(eTag:)).first ?? root
    mentions = []
  }

  /// `quoted`: the notes the event quotes. An unmarked tag of one of them gives no position.
  public init(tags: [Tag], quoted: Set<EventID> = []) {
    let references = tags.compactMap(EventReference.init(eTag:))
      .filter { $0.marker != nil || !quoted.contains($0.id) }
    if references.contains(where: { $0.marker == "root" || $0.marker == "reply" }) {
      let start = references.first { $0.marker == "root" }
      let answered =
        references.lastIndex { $0.marker == "reply" }
        ?? references.lastIndex { $0.marker == nil && $0.id != start?.id }
      root = start
      reply = answered.map { references[$0] } ?? start
      mentions = references.indices.filter { index in
        index != answered && references[index].marker != "root" && references[index].marker != "reply"
      }.map { references[$0] }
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
  /// The post this one answers and the start of its conversation (NIP-10, NIP-22). `nil` for one that answers none. The
  /// conversation is drawn and a reply's tags are written by this one rule, so a reply shows where it was written.
  public var replyReferences: (root: EventReference?, parent: EventReference)? {
    replyThread.flatMap { thread in thread.reply.map { (thread.root, $0) } }
  }

  /// The references of a note (NIP-10) or a comment (NIP-22) that answers another post. An unmarked `e` tag of a note
  /// that a `q` tag or a `nostr:` link in the text names too is a quote, as some clients write it, and says nothing of the
  /// place.
  public var replyThread: ThreadReferences? {
    if kind == 1111 {
      let thread = ThreadReferences(comment: tags)
      return thread.isReply ? thread : nil
    }
    guard kind == 1 else { return nil }
    let unmarked = Set(tags.compactMap(EventReference.init(eTag:)).filter { $0.marker == nil }.map(\.id))
    let thread = ThreadReferences(tags: tags, quoted: unmarked.isEmpty ? [] : quotedNotes(among: unmarked))
    return thread.isReply ? thread : nil
  }

  /// Those of `ids` this note quotes.
  private func quotedNotes(among ids: Set<EventID>) -> Set<EventID> {
    var quoted: Set<EventID> = []
    for case .event(let id, _, _) in quotes { quoted.insert(id) }
    if !ids.isSubset(of: quoted) { quoted.formUnion(NostrURI.notes(linkedIn: content)) }
    return quoted.intersection(ids)
  }

  /// NIP-18 quotes from the `q` tags.
  public var quotes: [QuoteReference] { tags.compactMap(QuoteReference.init(tag:)) }

  /// This note quotes the post: a `q` tag names it (NIP-18), or an `e` tag as clients wrote it before there was one,
  /// marked `mention`, or without a mark while a `nostr:` link in the text names it too.
  public func isQuote(of post: EventID) -> Bool {
    guard kind == 1 else { return false }
    let isTagged = quotes.contains { if case .event(post, _, _) = $0 { true } else { false } }
    if isTagged { return true }
    let named = tags.compactMap(EventReference.init(eTag:)).filter { $0.id == post }
    if named.contains(where: { $0.marker == "mention" }) { return true }
    return named.contains { $0.marker == nil } && NostrURI.notes(linkedIn: content).contains(post)
  }
}
