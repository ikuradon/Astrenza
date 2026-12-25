import NostrKit

/// The conversation around one post, as the post's detail lists it: the posts it replies to from the start of the
/// conversation down, the post, then its replies, oldest first, each followed by the replies to it. Pure: worked out
/// from the notes the store holds.
///
/// The place of a note is its NIP-10 parent (`Event.replyReferences`); a note that only mentions or quotes another has
/// none there. A place whose note cannot be shown stays, with the reason, so what answers it keeps its place under it.
public struct PostThread: Hashable, Sendable {
  /// One place in the conversation.
  public struct Entry: Hashable, Sendable, Identifiable {
    public let id: EventID
    /// How far a reply is indented: 0 for the parents, the post and the replies to it.
    public var depth = 0
    /// Why the place shows no note; `nil` when it shows it.
    public var missing: Missing?
    /// The note it answers; `nil` for one that starts a conversation or is not stored.
    public var answers: Answered?
    /// The place alone does not say whom it answers: the row says it.
    public var saysWhom = false
    /// How a reply is joined to the ones around it.
    public var lines = Lines()
    /// The last under a reply to the opened post.
    public var endsBranch = false

    public init(id: EventID, depth: Int = 0, missing: Missing? = nil) {
      self.id = id
      self.depth = depth
      self.missing = missing
    }
  }

  /// The note another one answers.
  public struct Answered: Hashable, Sendable {
    public let id: EventID
    public let author: PublicKey?

    public init(id: EventID, author: PublicKey?) {
      self.id = id
      self.author = author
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
  public private(set) var parents: [Entry]
  public private(set) var opened: Entry
  public private(set) var replies: [Entry]
  /// There are replies after the last one of `replies`.
  public let isCut: Bool
  /// The start of the conversation the opened post is in, stored or not: what its tags say, else what stands on top. `nil`
  /// for a post that answers none, and while it is not known.
  public let start: EventID?
  /// The notes the conversation names and the store does not hold, with where they may be found.
  public let wanted: [EventID: NoteHints]
  /// The same, the most needed first: the opened post, those above it, those with replies under them here, then those
  /// that may lead here.
  public let wantedInOrder: [EventID]

  /// Replies nested deeper are indented no further, so a long exchange keeps the width to be read in.
  public static let depthCap = 4

  /// `notes`: the stored events of the conversation, any others among them are left out. `deleted`: those whose author
  /// deleted them. `lookups`: how the lookups of notes not stored ended. `limit`: how many replies are listed.
  public init(
    opened id: EventID, notes: ConversationNotes, deleted: Set<EventID> = [], lookups: [EventID: Missing] = [:],
    limit: Int = .max
  ) {
    var builder = PostThreadBuilder(opened: id, notes: notes, deleted: deleted)
    parents = builder.takeParents()
    opened = builder.entry(id)
    let top = parents.first.flatMap { $0.missing == nil && $0.answers == nil ? $0.id : nil }
    start = notes.places[id].flatMap { $0.root?.id ?? top }
    let replies = builder.takeReplies(start: start ?? id)
    isCut = replies.count > limit
    self.replies = PostThreadBuilder.joined(Array(replies.prefix(limit)), under: id)
    (wanted, wantedInOrder) = (builder.wanted, builder.wantedInOrder)
    take(lookups)
  }

  /// The same conversation with what is known now of the notes that are not stored.
  public func with(lookups: [EventID: Missing]) -> PostThread {
    var thread = self
    thread.take(lookups)
    return thread
  }

  private mutating func take(_ lookups: [EventID: Missing]) {
    func update(_ entry: inout Entry) {
      if wanted[entry.id] != nil { entry.missing = lookups[entry.id] ?? .loading }
    }
    for index in parents.indices { update(&parents[index]) }
    update(&opened)
    for index in replies.indices { update(&replies[index]) }
  }
}

extension PostThread {
  /// Where the line to a reply comes from.
  public enum Joint: Hashable, Sendable {
    /// None: a reply to the opened post, or one below others whose line would not say which it answers.
    case none
    /// From the line of the level before its own, which goes on to another reply below when `continues`.
    case branch(continues: Bool)
    /// Straight down from the row above, which it answers: past the last level.
    case straight
  }

  /// The lines at the leading edge of a reply. Level n is the line that hangs from a reply indented n times and leads to
  /// the replies to it.
  public struct Lines: Hashable, Sendable {
    /// The levels whose line runs beside the whole row, to a reply further down.
    public var passing: [Int] = []
    public var top = Joint.none
    /// A line leaves the row's picture down to a reply to it.
    public var hangs = false

    public init() {}
  }
}
