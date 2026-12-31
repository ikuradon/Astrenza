import AstrenzaCore
import NostrKit
import RelayCore

/// How a post's conversation is asked for (docs/spec.md, "Post detail"), pure: `handle` takes what the store holds and
/// how each question ended, and says what to ask next.
///
/// First what names the opened post and what names the start of the conversation, each in a question of its own, or a
/// busy conversation would take the pages of the post's own replies. Then the replies to every reply found, since many
/// name only the note they answer, and by id the posts that are missing between two others; the replies to one that is
/// not found are asked for all the same. A relay that runs out of pages goes on where it stopped. It ends when nothing
/// is left to ask, or at a number of posts, of questions or of posts looked for, from where `more` goes on.
public struct ConversationWalk: Sendable {
  /// A stored post, or one a stored post names.
  public struct Post: Hashable, Sendable {
    public let id: EventID
    /// `nil` while it is not stored.
    public let author: PublicKey?
    public let createdAt: Int64

    public init(id: EventID, author: PublicKey?, createdAt: Int64 = 0) {
      (self.id, self.author, self.createdAt) = (id, author, createdAt)
    }
  }

  /// What the store holds of the conversation.
  public struct Stored: Hashable, Sendable {
    public var opened: Post
    /// The start of the conversation, once it is known and is not the opened post.
    public var start: Post?
    /// The replies in the order they are listed, the places of missing ones among them.
    public var replies: [Post]
    /// More of them are stored than are listed.
    public var isCut = false
    /// The posts that are named and not stored, the most needed first.
    public var missing: [EventID]
    /// The opened post is an article of which no version is stored: it has no id yet that an answer could name.
    public var isUnread = false

    public init(opened: Post, start: Post? = nil, replies: [Post] = [], isCut: Bool = false, missing: [EventID] = []) {
      (self.opened, self.start, self.replies, self.isCut, self.missing) = (opened, start, replies, isCut, missing)
    }
  }

  /// Asks for the replies to some posts, and for the deletions of them.
  public struct Question: Hashable, Sendable {
    public let number: Int
    /// The opened post or the start: the relays where it was seen may have its replies.
    public let isTop: Bool
    public let spec: QuerySpec
    /// Only what is newer than what was asked for before.
    public let isNews: Bool
  }

  /// Looks for missing posts by their ids.
  public struct Lookup: Hashable, Sendable {
    public let number: Int
    public let ids: [EventID]
  }

  public enum Input: Hashable, Sendable {
    /// Asks for everything: the post was opened, the network came back, or the user tries again.
    case begin
    /// Asks for everything anew, also while it is asked for: who answered before a pull does not answer the pull. Whatever
    /// ran until now is over: how its questions and lookups end counts for nothing, and the caller says no `learned` for
    /// it any more.
    case pull
    case stored(Stored)
    /// `nil`: the sync stopped first. What the question brought is in the store and was given before.
    case ended(Question, QueryEnd?)
    case lookedUp(Lookup)
    /// The people of a `learn` of whom the store can say now where they read.
    case learned(readable: Set<PublicKey>)
    /// The user wants more than the limits allowed so far. `stored` must follow, read with the new `limit`.
    case more
    /// Asks for what is newer than this second, unless something is asked already.
    case news(since: Int64)
    /// `wake` came.
    case tick
  }

  public enum Command: Hashable, Sendable {
    case ask(Question)
    case lookUp(Lookup)
    /// Find out where these people read, and answer `learned`.
    case learn([PublicKey])
  }

  public enum Status: Hashable, Sendable {
    case looking
    /// Every relay asked answered to the end.
    case complete
    case unanswered
    /// A limit was reached: there can be more.
    case more
  }

  /// Posts a conversation may bring before the user asks for more, and how many more each time.
  public static let posts = 1_000
  static let questions = 30
  /// Posts looked for by id, before the user asks for more.
  static let lookups = 200
  /// Posts named in one question (relays limit how many tag values a filter may have) and in one lookup.
  static let postsPerQuestion = 100
  static let postsPerLookup = 50
  static let questionsAtOnce = 3
  static let lookupsAtOnce = 3
  static let pages = 10
  /// How long a reply found waits for others, to be asked for with them.
  static let patience = Interval.seconds(2)

  /// How many replies may be listed now.
  public private(set) var limit: Int
  private let step: Int
  /// When to call `tick`.
  public private(set) var wake: Instant?
  private var stored: Stored?
  /// From `begin` or `more` until nothing is left to ask. What new posts lead to later is asked without a word.
  private var isLooking = false
  private var settled = Status.complete
  private var isUnanswered = false
  private var running: [Int: Question] = [:]
  private var lastQuestion = 0
  /// Asked since the last time nothing was left to ask.
  private var questionsAsked = 0
  private var lookupsRunning: Set<Int> = []
  private var lastLookup = 0
  private var lookupsLeft = Self.lookups
  private var sought: Set<EventID> = []
  /// Those of the `sought` whose lookup ended.
  private var lookedUp: Set<EventID> = []
  private var asked: Set<EventID> = []
  private var waitingSince: Instant?
  /// The tops asked for, with those of their readers whose relays were known.
  private var topsAsked: [EventID: Set<PublicKey>] = [:]
  private var learning: Set<PublicKey> = []
  private var learnsRunning = 0
  private var readable: Set<PublicKey> = []
  /// Where a relay stopped, to be asked on from there.
  private var rests: [QuerySpec] = []

  public init(posts: Int = Self.posts) {
    (limit, step) = (posts, posts)
  }

  public var status: Status { isLooking ? .looking : settled }

  /// The missing posts that nobody looks for until the user wants more.
  public var leftOut: [EventID] {
    guard !isLooking, lookupsLeft == 0 else { return [] }
    return stored?.missing.filter { !sought.contains($0) } ?? []
  }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    switch input {
    case .pull:
      (isLooking, running, lookupsRunning, learnsRunning, waitingSince) = (false, [:], [], 0, nil)
      fallthrough
    case .begin:
      guard !isLooking else { return [] }
      (sought, lookedUp, asked, topsAsked, learning, rests) = ([], [], [], [:], [], [])
      (isLooking, isUnanswered, questionsAsked, lookupsLeft) = (true, false, 0, Self.lookups)
    case .stored(let conversation): stored = conversation
    case .ended(let question, let end): ended(question, end)
    case .lookedUp(let lookup): ended(lookup)
    case .learned(let readable):
      learnsRunning -= 1
      self.readable.formUnion(readable)
    case .more:
      guard !isLooking, settled == .more else { return [] }
      limit += step
      // What is stored is read again with the new limit first.
      (isLooking, questionsAsked, lookupsLeft, stored) = (true, 0, Self.lookups, nil)
    case .news(let second): return news(since: second)
    case .tick: break
    }
    return next(now)
  }

  private mutating func ended(_ lookup: Lookup) {
    if lookupsRunning.remove(lookup.number) != nil { lookedUp.formUnion(lookup.ids) }
  }

  private mutating func ended(_ question: Question, _ end: QueryEnd?) {
    guard running.removeValue(forKey: question.number) != nil, !question.isNews else { return }
    var reasons: [QueryPartialReason] = []
    switch end {
    case .complete: return
    case .partial(let named): reasons = named
    case nil: isUnanswered = true
    }
    for reason in reasons {
      guard case .cut(let relay, let second) = reason else {
        if reason != .mobileData { isUnanswered = true }
        continue
      }
      var rest = question.spec
      (rest.recipients, rest.others, rest.hints, rest.relays, rest.until) = ([], [], [], [relay], second)
      rests.append(rest)
    }
  }

  // MARK: What is next

  private func tops(of stored: Stored) -> [Post] {
    [stored.opened] + (stored.start.map { $0.id == stored.opened.id ? [] : [$0] } ?? [])
  }

  private mutating func next(_ now: Instant) -> [Command] {
    guard let stored, isLooking || !topsAsked.isEmpty else { return [] }
    var commands = lookUp(stored.missing)
    // Who wrote the opened post, and what it reposts or answers, decide what else is asked for.
    let isKnown = stored.opened.author != nil || (sought.contains(stored.opened.id) && lookupsRunning.isEmpty)
    if isKnown { commands += ask(stored, now) } else { wake = nil }
    if isKnown, running.isEmpty, lookupsRunning.isEmpty, learnsRunning == 0, waitingSince == nil { settle(stored) }
    return commands
  }

  private mutating func lookUp(_ missing: [EventID]) -> [Command] {
    var commands: [Command] = []
    var left = missing.filter { !sought.contains($0) }[...]
    while lookupsRunning.count < Self.lookupsAtOnce, lookupsLeft > 0, !left.isEmpty {
      let ids = Array(left.prefix(min(Self.postsPerLookup, lookupsLeft)))
      left = left.dropFirst(ids.count)
      lookupsLeft -= ids.count
      sought.formUnion(ids)
      lastLookup += 1
      lookupsRunning.insert(lastLookup)
      commands.append(.lookUp(Lookup(number: lastLookup, ids: ids)))
    }
    return commands
  }

  private mutating func ask(_ stored: Stored, _ now: Instant) -> [Command] {
    var commands: [Command] = []
    let tops = tops(of: stored)
    let readers = tops.compactMap(\.author).reduce(into: [PublicKey]()) { if !$0.contains($1) { $0.append($1) } }
    let unknown = readers.filter { learning.insert($0).inserted && !readable.contains($0) }
    if !unknown.isEmpty {
      learnsRunning += 1
      commands.append(.learn(unknown))
    }
    let reachable = readable.intersection(readers)
    // Again once it is known where one of them reads: the replies are written there.
    for top in tops where topsAsked[top.id].map({ !reachable.isSubset(of: $0) }) ?? true {
      topsAsked[top.id] = reachable
      asked.insert(top.id)
      if stored.isUnread { continue }
      commands.append(ask(Self.spec([top.id], readers: readers), isTop: true))
    }
    wake = nil
    // The replies to a missing post once nobody has it: with it they are asked for where its author reads, too.
    let waiting = stored.replies.filter {
      !asked.contains($0.id) && ($0.author != nil || lookedUp.contains($0.id))
    }
    waitingSince = waiting.isEmpty && rests.isEmpty ? nil : waitingSince ?? now
    guard let since = waitingSince, !isFull(stored) else {
      waitingSince = nil
      return commands
    }
    while running.count < Self.questionsAtOnce, questionsAsked < Self.questions, !rests.isEmpty {
      commands.append(ask(rests.removeFirst()))
    }
    var left = waiting[...]
    while running.count < Self.questionsAtOnce, questionsAsked < Self.questions, !left.isEmpty {
      let isDue = left.count >= Self.postsPerQuestion || running.isEmpty || now >= since + Self.patience
      guard isDue else { break }
      let some = left.prefix(Self.postsPerQuestion)
      left = left.dropFirst(some.count)
      asked.formUnion(some.map(\.id))
      var spec = Self.spec(some.map(\.id), readers: readers)
      spec.others = Array(Set(some.compactMap(\.author)).subtracting(readers)).sorted()
      commands.append(ask(spec))
    }
    if left.isEmpty, rests.isEmpty { waitingSince = nil }
    if !left.isEmpty, running.count < Self.questionsAtOnce { wake = since + Self.patience }
    return commands
  }

  /// No more is asked for until the user wants more.
  private func isFull(_ stored: Stored) -> Bool {
    stored.isCut || stored.replies.count >= limit || questionsAsked >= Self.questions
  }

  private mutating func ask(_ spec: QuerySpec, isTop: Bool = false, isNews: Bool = false) -> Command {
    lastQuestion += 1
    questionsAsked += 1
    let question = Question(number: lastQuestion, isTop: isTop, spec: spec, isNews: isNews)
    running[lastQuestion] = question
    return .ask(question)
  }

  private static func spec(_ ids: [EventID], readers: [PublicKey]) -> QuerySpec {
    // No coverage: a reply can reach a relay long after it was written, below what an earlier visit saw.
    var spec = QuerySpec(
      authors: [], kinds: [1, 5], tags: ["e": ids.map(\.hex)], pages: pages, recordsCoverage: false)
    spec.recipients = readers
    return spec
  }

  /// Nothing runs and nothing waits.
  private mutating func settle(_ stored: Stored) {
    let isLeft =
      !rests.isEmpty || stored.replies.contains { !asked.contains($0.id) }
      || stored.missing.contains { !sought.contains($0) }
    let hasMore = stored.isCut || isLeft
    if isLooking { settled = hasMore ? .more : isUnanswered ? .unanswered : .complete }
    if hasMore { settled = .more }
    (isLooking, questionsAsked) = (false, hasMore ? questionsAsked : 0)
  }

  private mutating func news(since second: Int64) -> [Command] {
    guard let stored, !stored.isUnread, !isLooking, running.isEmpty, !topsAsked.isEmpty else { return [] }
    let tops = tops(of: stored)
    let newest = stored.replies.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    var spec = Self.spec(
      (tops + newest.prefix(Self.postsPerQuestion - tops.count)).map(\.id), readers: tops.compactMap(\.author))
    spec.since = second
    questionsAsked -= 1
    return [ask(spec, isNews: true)]
  }
}
