import NostrKit

/// The conversation around one post, as the post's detail lists it: the posts it replies to from the start of the
/// conversation down, the post, then its replies, oldest first, each followed by the replies to it. Pure: worked out
/// from the notes the store holds and how the lookups of the others ended.
///
/// The place of a note is its NIP-10 parent (`parent(of:)`); a note that only mentions or quotes another has none
/// there. A place whose note cannot be shown stays, with the reason, so what answers it keeps its place under it.
public struct PostThread: Hashable, Sendable {
  /// One place in the conversation.
  public struct Entry: Hashable, Sendable, Identifiable {
    public let id: EventID
    /// How far a reply is indented: 0 for the parents, the post and the replies to it.
    public var depth = 0
    /// Why the place shows no note; `nil` when it shows it.
    public var missing: Missing?

    public init(id: EventID, depth: Int = 0, missing: Missing? = nil) {
      self.id = id
      self.depth = depth
      self.missing = missing
    }
  }

  /// Why a place shows no note.
  public enum Missing: Hashable, Sendable {
    /// Not stored: asked for, or about to be.
    case loading
    /// Every relay asked answered without it.
    case notFound
    /// The lookup ended otherwise: a refusal, a timeout, no relay to ask.
    case failed
    /// Its author deleted it.
    case deleted
    /// The stored event is of a kind the app does not draw.
    case unsupported(kind: Int)
  }

  /// The posts the opened one replies to, from the start of the conversation down.
  public let parents: [Entry]
  public let opened: Entry
  public let replies: [Entry]
  /// The notes the conversation names and the store does not hold, with where they may be found.
  public let wanted: [EventID: NoteHints]

  /// Replies nested deeper are indented no further, so a long exchange keeps the width to be read in.
  public static let depthCap = 4

  /// `notes`: the stored events of the conversation, any others among them are left out. `deleted`: those whose author
  /// deleted them. `lookups`: how the lookups of notes not stored ended.
  public init(
    opened id: EventID, notes: [EventID: Event], deleted: Set<EventID> = [], lookups: [EventID: Missing] = [:]
  ) {
    var builder = Builder(opened: id, notes: notes, deleted: deleted, lookups: lookups)
    parents = builder.takeParents()
    opened = builder.entry(id)
    replies = builder.takeReplies()
    wanted = builder.wanted
  }

  /// The note `event` answers and the start of its conversation (NIP-10). `nil` for a note that answers none: also one
  /// that quotes the note its only unmarked `e` tag names (a `q` tag names it too), which some clients write.
  public static func references(of event: Event) -> (root: EventReference?, parent: EventReference)? {
    guard event.kind == 1 else { return nil }
    let references = event.threadReferences
    guard let parent = references.reply else { return nil }
    if parent.marker == nil {
      for case .event(let quoted, _, _) in event.quotes where quoted == parent.id { return nil }
    }
    return (references.root, parent)
  }
}

private struct Builder {
  let opened: EventID
  let notes: [EventID: Event]
  let deleted: Set<EventID>
  let lookups: [EventID: PostThread.Missing]
  var wanted: [EventID: NoteHints] = [:]
  /// The notes that have a place already: each is shown once, whatever the tags say (a cycle included).
  private var placed: Set<EventID>

  init(opened: EventID, notes: [EventID: Event], deleted: Set<EventID>, lookups: [EventID: PostThread.Missing]) {
    self.opened = opened
    self.notes = notes
    self.deleted = deleted
    self.lookups = lookups
    placed = [opened]
    if notes[opened] == nil { wanted[opened] = NoteHints() }
  }

  func entry(_ id: EventID, depth: Int = 0) -> PostThread.Entry {
    var entry = PostThread.Entry(id: id, depth: depth)
    if let note = notes[id] {
      if deleted.contains(id) {
        entry.missing = .deleted
      } else if note.kind != 1 {
        entry.missing = .unsupported(kind: note.kind)
      }
    } else {
      entry.missing = lookups[id] ?? .loading
    }
    return entry
  }

  /// A note not stored is wanted, with what `event`, which names it, says of where it is.
  private mutating func want(_ reference: EventReference, namedBy event: Event) {
    guard notes[reference.id] == nil else { return }
    // Without an author in the `e` tag: a note with one `p` tag answers that person.
    let named = event.tags.filter { $0.name == "p" }
    let author = reference.author ?? (named.count == 1 ? named.first?.value.flatMap(PublicKey.init(hex:)) : nil)
    let hints = NoteHints(explicit: reference.relay.map { [$0] } ?? [], author: author, referencing: [event.id])
    wanted[reference.id] = wanted[reference.id].map { $0.merged(with: hints) } ?? hints
  }

  // MARK: Parents

  /// Up from the opened post. Where the chain breaks at a note not stored, the start of the conversation, which a reply
  /// names too, still goes on top when it is stored.
  mutating func takeParents() -> [PostThread.Entry] {
    var above: [PostThread.Entry] = []
    var below = notes[opened]
    while let event = below, let (root, parent) = PostThread.references(of: event) {
      if let root { want(root, namedBy: event) }
      want(parent, namedBy: event)
      guard placed.insert(parent.id).inserted else { break }
      above.append(entry(parent.id))
      below = notes[parent.id]
      if below == nil, let root, notes[root.id] != nil, placed.insert(root.id).inserted {
        above.append(entry(root.id))
        below = notes[root.id]
      }
    }
    return above.reversed()
  }

  // MARK: Replies

  /// The replies to the opened post, each followed by the replies to it. A note of this conversation whose parent is not
  /// stored shows under that parent's empty place; one whose tags lead nowhere (a parent that answers nothing, a cycle)
  /// shows as a reply to the opened post: it named that post as the start.
  mutating func takeReplies() -> [PostThread.Entry] {
    var children: [EventID: [Event]] = [:]
    var ofThisConversation: [Event] = []
    for note in notes.values where !placed.contains(note.id) {
      guard let (root, parent) = PostThread.references(of: note) else { continue }
      children[parent.id, default: []].append(note)
      if root?.id == opened { ofThisConversation.append(note) }
    }
    for id in children.keys { children[id]?.sort(by: Self.isOlder) }
    ofThisConversation.sort(by: Self.isOlder)
    // A missing parent sits where the oldest reply to it would.
    var top = (children[opened] ?? []).map { (id: $0.id, order: $0) }
    for note in ofThisConversation {
      guard let (_, parent) = PostThread.references(of: note), notes[parent.id] == nil, !placed.contains(parent.id),
        !top.contains(where: { $0.id == parent.id })
      else { continue }
      top.append((parent.id, note))
    }
    top.sort { Self.isOlder($0.order, $1.order) }
    var replies: [PostThread.Entry] = []
    for (id, _) in top { place(id, children, into: &replies) }
    for note in ofThisConversation { place(note.id, children, into: &replies) }
    return Self.withoutEmptyDeletions(replies).map { reply in
      PostThread.Entry(id: reply.id, depth: min(reply.depth, PostThread.depthCap), missing: reply.missing)
    }
  }

  /// `id` and everything under it, unless it has a place already. No recursion: a chain can be hundreds of notes long.
  private mutating func place(
    _ id: EventID, _ children: [EventID: [Event]], into replies: inout [PostThread.Entry]
  ) {
    var waiting = [(id: id, depth: 0)]
    while let next = waiting.popLast() {
      guard placed.insert(next.id).inserted else { continue }
      replies.append(entry(next.id, depth: next.depth))
      let answers = children[next.id] ?? []
      if notes[next.id] == nil {
        for answer in answers {
          if let (_, parent) = PostThread.references(of: answer) { want(parent, namedBy: answer) }
        }
      }
      waiting += answers.reversed().map { ($0.id, next.depth + 1) }
    }
  }

  /// A deleted reply keeps its place only for the replies under it.
  private static func withoutEmptyDeletions(_ replies: [PostThread.Entry]) -> [PostThread.Entry] {
    var kept: [PostThread.Entry] = []
    for reply in replies.reversed() {
      if reply.missing == .deleted, (kept.last?.depth ?? 0) <= reply.depth { continue }
      kept.append(reply)
    }
    return kept.reversed()
  }

  private static func isOlder(_ lhs: Event, _ rhs: Event) -> Bool {
    lhs.createdAt != rhs.createdAt ? lhs.createdAt < rhs.createdAt : lhs.id < rhs.id
  }
}
