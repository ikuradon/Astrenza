import HomeTimeline
import NostrKit
import Observation
import Sync
import SyncCore
import TimelineSources
import ZapCore

/// A post's detail: `run()` shows the conversation the store holds (`PostThreadFeed`), then asks the relays for what is
/// missing: the posts above it by id, its replies by the tags that name it, and the replies to those. Everything they
/// bring reaches the screen from the store. Lives with the tabs like a pushed profile (`AccountTabsModel`), so another
/// tab or a screen pushed over it does not end it.
@MainActor @Observable
final class PostDetailModel {
  /// The post asked for; a repost's detail is its original's.
  let named: EventID
  let source: PostThreadSource
  /// Relays are asked now.
  private(set) var asking = false
  /// The relays asked for the replies did not all answer, so none shown does not mean there is none.
  private(set) var unanswered = false
  /// What the post got in zaps, once a receipt was found that counts.
  private(set) var zaps: ZapTotal?
  /// Set when the store could not be read.
  private(set) var problem: String?
  /// The user opened the "N earlier posts".
  var showsEarlier = false
  @ObservationIgnored private let session: AccountSession
  /// Where the address that named the post says it is (NIP-19).
  @ObservationIgnored private let hints: NoteHints?
  /// Kept over a restart of the sync: the store stays, and its reads go on counting.
  @ObservationIgnored private var feed: PostThreadFeed?
  @ObservationIgnored private var sync: (any AccountSync)?
  /// The notes looked up since the relays were last asked: one that was not found is not asked for again until then.
  @ObservationIgnored private var sought: Set<EventID> = []
  @ObservationIgnored private var asks = 0

  /// Parents stay in view up to this many; from one more on, those above the nearest `nearParents` collapse.
  static let openParents = 3
  static let nearParents = 2
  /// Pages of replies a relay may send: enough for a conversation of several hundred.
  static let replyPages = 10
  /// How often the replies found are asked for replies to them, and for how many of them at a time (relays limit how
  /// many tag values a filter may name).
  static let replyRounds = 4
  static let repliesAsked = 100
  /// Notes in one lookup, as the resolvers' batches.
  static let lookupBatch = 50

  init(session: AccountSession, post: EventID, hints: NoteHints? = nil) {
    self.session = session
    self.hints = hints
    named = post
    source = PostThreadSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
  }

  /// The parents shown and how many are collapsed above them.
  var parents: (collapsed: Int, shown: ArraySlice<PostThread.Entry>) {
    let parents = source.thread?.parents ?? []
    guard !showsEarlier, parents.count > Self.openParents else { return (0, parents[...]) }
    return (parents.count - Self.nearParents, parents.suffix(Self.nearParents))
  }

  /// The replies to `ids`, and the deletions of them, from the account's relays and from those `author` reads.
  static func repliesSpec(to ids: [EventID], author: PublicKey?) -> QuerySpec {
    // No coverage: a reply can reach a relay long after it was written, below what an earlier visit saw.
    var spec = QuerySpec(
      authors: [], kinds: [1, 5], tags: ["e": ids.map(\.hex)], pages: replyPages, recordsCoverage: false)
    spec.recipients = author.map { [$0] } ?? []
    return spec
  }

  // MARK: Run

  func run() async {
    (sync, asking) = (nil, false)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    guard !Task.isCancelled else { return }
    let sync = inputs.sync
    feed = feed ?? PostThreadFeed(store: inputs.store)
    self.sync = sync
    await reload()
    let first = await HomeTimelineModel.firstState(sync)
    guard !Task.isCancelled else { return }
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let states = Task { await self.follow(sync, from: first) }
    let ask = Task { await self.ask() }
    defer {
      ask.cancel()
      states.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events where source.touches(batch) {
      source.noteDeletions(in: batch)
      await reload()
    }
  }

  /// Mobile data mode reaches the resolvers, and the relays are asked again when the network comes back.
  private func follow(_ sync: any AccountSync, from first: SyncState) async {
    var before = first
    for await state in await sync.states() {
      if state.resolveNetwork != before.resolveNetwork {
        source.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      if before.paused == .networkPathDown, state.paused != .networkPathDown { Task { await ask() } }
      before = state
    }
  }

  /// The account's mutes changed: what shows dims now, and collapses at the next pull.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    Task { await reload() }
  }

  /// Reads the conversation from the store again.
  private func reload() async {
    guard let feed else { return }
    do {
      source.take(try await feed.read(named, mutes: source.mutes))
      problem = nil
    } catch {
      problem = Self.readProblem
    }
  }

  private static let readProblem = String(localized: "The post could not be read from this device's store.")

  // MARK: Relays

  /// Pull to refresh: the mutes as of now, then the relays. In a task of its own: SwiftUI cancels the refresh action's
  /// when the screen draws again.
  func refresh() async {
    await Task {
      let rules = session.refreshMutes()
      if rules.version > source.mutes.version { source.setMutes(rules) }
      await reload()
      source.settleMutes()
      await ask()
    }.value
  }

  /// Asks the relays for what the conversation lacks, once at a time.
  func ask() async {
    guard let sync, !asking else { return }
    asks += 1
    let number = asks
    asking = true
    sought = []
    // The post first: who wrote it, and what it reposts, decide what else is asked for.
    if source.openedAuthor == nil { await findMissing(sync) }
    async let above: Void = findMissing(sync)
    async let below: Void = askForReplies(sync)
    async let zaps: Void = askForZaps(sync)
    _ = await (above, below)
    // The replies may answer posts that are not stored.
    await findMissing(sync)
    if number == asks { asking = false }
    await zaps
  }

  /// Looks up the posts the conversation names and the store lacks, then those they name in turn, up to its start.
  private func findMissing(_ sync: any AccountSync) async {
    while isCurrent(sync), let wanted = source.thread?.wanted {
      let ids = Array(wanted.keys.filter { !sought.contains($0) }.sorted().prefix(Self.lookupBatch))
      guard !ids.isEmpty else { return }
      sought.formUnion(ids)
      source.lookupBegan(ids)
      // As a tap, which mobile data mode allows the full plan: the user opened this conversation.
      var known = wanted.filter { ids.contains($0.key) }
      if known[named] != nil, let hints { known[named] = hints }
      let result = await sync.lookUpNotes(ids, hints: known, tapped: true)
      guard isCurrent(sync) else { return }
      await reload()
      source.lookupEnded(result)
    }
  }

  /// Asks for the replies to the post, then for the replies to those. In the middle of a conversation the first round
  /// asks for the replies to its start too: every reply names that, so a long exchange below the post and the posts
  /// above it come at once, not one after another. In a query of their own, or a busy conversation would take the pages
  /// of the post's own replies. Notes that do not name the start are named only by the answers to them, so each round's
  /// replies are asked for in the next. When the author's relay list was not stored, everything is asked again once it
  /// came: the replies are where the author reads.
  private func askForReplies(_ sync: any AccountSync) async {
    async let learned = learnRelays(sync)
    var waitsForRelays = true
    var asked: Set<EventID> = []
    for _ in 0..<Self.replyRounds {
      let ids = Array(source.answerable.filter { !asked.contains($0) }.prefix(Self.repliesAsked))
      guard !ids.isEmpty else { break }
      asked.formUnion(ids)
      let author = source.openedAuthor
      let isFirst = ids.contains { $0 == source.thread?.opened.id }
      async let whole = isFirst ? conversation(author: author, on: sync) : nil
      let end = await ended(Self.repliesSpec(to: ids, author: author), on: sync)
      _ = await whole
      guard isCurrent(sync), let end else { return }
      if isFirst { unanswered = Self.isUnanswered(end) }
      await reload()
      if waitsForRelays {
        waitsForRelays = false
        if await learned { asked = [] }
      }
    }
  }

  /// Asks for what names the start of the conversation the post is in; nothing for a post that starts one.
  private func conversation(author: PublicKey?, on sync: any AccountSync) async -> QueryEnd? {
    guard let start = source.conversationStart else { return nil }
    return await ended(Self.repliesSpec(to: [start], author: author), on: sync)
  }

  /// Fetches the post's author's relay list when the store has none that names a relay the author reads; whether it
  /// does now.
  private func learnRelays(_ sync: any AccountSync) async -> Bool {
    guard let author = source.openedAuthor, let feed else { return false }
    func known() async -> Bool {
      !QueryPlanner.readRelays(of: author, lists: (try? await feed.relayLists(of: author)) ?? []).isEmpty
    }
    guard await !known() else { return false }
    let spec = QuerySpec(authors: [author], kinds: [RelayLists.relayListKind], pages: 1, recordsCoverage: false)
    guard await ended(spec, on: sync) != nil else { return false }
    return await known()
  }

  /// Runs `spec` and returns how it ended; `nil` when the task was cancelled or the sync stopped first. What it brings
  /// reaches the screen as the store's batches.
  private func ended(_ spec: QuerySpec, on sync: any AccountSync) async -> QueryEnd? {
    for await update in await sync.query(spec, readsLocal: false) {
      if case .ended(let end) = update { return end }
    }
    return nil
  }

  /// Some relay asked said nothing; `nil`: the query never ended.
  static func isUnanswered(_ end: QueryEnd?) -> Bool {
    guard case .partial(let reasons) = end else { return end == nil }
    return reasons.contains { $0 != .mobileData }
  }

  private func isCurrent(_ sync: any AccountSync) -> Bool { self.sync === sync && !Task.isCancelled }
}

/// The post's zaps (docs/spec.md, "Zaps"): the receipts the store and the relays have, of which only those count that
/// the server of the author's address signed.
extension PostDetailModel {
  static func zapsSpec(of post: EventID, author: PublicKey) -> QuerySpec {
    // No coverage, as for the replies.
    var spec = QuerySpec(
      authors: [], kinds: [ZapReceipt.kind], tags: ["e": [post.hex]], pages: replyPages, recordsCoverage: false)
    spec.recipients = [author]
    return spec
  }

  private func askForZaps(_ sync: any AccountSync) async {
    guard ZapFeature.isOn, let author = source.openedAuthor, let post = source.thread?.opened.id else { return }
    await countZaps(of: post, by: author)
    guard await ended(Self.zapsSpec(of: post, author: author), on: sync) != nil, isCurrent(sync) else { return }
    await countZaps(of: post, by: author)
  }

  /// The author's server is asked for its key only when there is a receipt to check.
  private func countZaps(of post: EventID, by author: PublicKey) async {
    let filter = Filter(kinds: [ZapReceipt.kind], tagValues: ["e": [post.hex]])
    let receipts = await session.writer.read {
      try $0.events(matching: filter).compactMap(ZapReceipt.init).filter { $0.post == post && $0.recipient == author }
    }
    guard let receipts, !receipts.isEmpty, let receiver = await session.zapReceiver(of: author) else { return }
    let total = await Task.detached { ZapTotal(receipts.filter { $0.counts(for: receiver) }) }.value
    if total.amount > 0, total != zaps { zaps = total }
  }
}
