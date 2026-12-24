import Foundation
import HomeTimeline
import NostrKit
import Observation
import Sync
import SyncCore
import TimelineSources
import ZapCore

/// A post's detail: `run()` shows the conversation the store holds (`PostThreadFeed`), then asks the relays for what is
/// missing (`PostDetailModel+Relays.swift`). Everything they bring reaches the screen from the store, as rows of the
/// timeline's list (`PostThreadRows`). Lives with the tabs like a pushed profile (`AccountTabsModel`), so another tab or
/// a screen pushed over it does not end it.
@MainActor @Observable
final class PostDetailModel {
  /// The post asked for; a repost's detail is its original's.
  let named: EventID
  let source: PostThreadSource
  let rows: PostThreadRows
  /// What the post got in zaps, once a receipt was found that counts.
  private(set) var zaps: ZapTotal?
  /// Set when the store could not be read.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  /// Where the address that named the post says it is (NIP-19).
  @ObservationIgnored let hints: NoteHints?
  /// Kept over a restart of the sync: the store stays, and its reads go on counting.
  @ObservationIgnored private(set) var feed: PostThreadFeed?
  @ObservationIgnored private(set) var sync: (any AccountSync)?
  /// The sync's: nothing is asked for by itself then, and only the usual relays are.
  @ObservationIgnored private(set) var isMobileData = false
  @ObservationIgnored private(set) var isPaused = false

  /// How the conversation is asked for; `nil` until this run began to.
  @ObservationIgnored var walk: ConversationWalk?
  /// What runs for it, by number, until the run ends.
  @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var lastTask = 0
  @ObservationIgnored private var runs = 0
  @ObservationIgnored var wake: Task<Void, Never>?
  /// The people whose relays were asked for because a reply of theirs was found.
  @ObservationIgnored var learned: Set<PublicKey> = []
  /// Those who wait for the first answers.
  @ObservationIgnored var waiting: [CheckedContinuation<Void, Never>] = []
  /// When relays were last asked for the newest replies, and until when what they have is known, in seconds.
  @ObservationIgnored var lastAsked: Int64 = 0
  @ObservationIgnored var knownUntil: Int64 = 0
  @ObservationIgnored private var news: Task<Void, Never>?
  /// How often they are asked again while the screen is open. Tests set it.
  @ObservationIgnored var newsInterval = Duration.seconds(30)
  @ObservationIgnored private var zapsAreDue = false
  /// Stored batches that came while the conversation was read.
  @ObservationIgnored private var unread: [Event] = []
  @ObservationIgnored private var isReading = false

  init(session: AccountSession, post: EventID, hints: NoteHints? = nil) {
    self.session = session
    self.hints = hints
    named = post
    source = PostThreadSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    rows = PostThreadRows(source, host: .display())
    rows.refreshAction = { [weak self] in await self?.refresh() }
    rows.askAgain = { [weak self] in self?.askAgain() }
  }

  /// Relays are asked now.
  var asking: Bool { rows.status == .looking }

  // MARK: The screen

  func appeared() {
    rows.start()
    news?.cancel()
    news = Task { [weak self] in
      while !Task.isCancelled, let interval = self?.newsInterval {
        self?.askForNews()
        try? await Task.sleep(for: interval)
      }
    }
  }

  func disappeared() {
    rows.stop()
    news?.cancel()
    news = nil
  }

  // MARK: Run

  func run() async {
    endTasks()
    runs += 1
    let run = runs
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    guard !Task.isCancelled, run == runs else { return }
    let sync = inputs.sync
    feed = feed ?? PostThreadFeed(store: inputs.store)
    self.sync = sync
    // A new run may have begun when this one sees that it is over.
    defer { if run == runs { endTasks() } }
    await reload()
    let first = await HomeTimelineModel.firstState(sync)
    guard !Task.isCancelled else { return }
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let states = Task { await self.follow(sync, from: first) }
    begin()
    defer {
      states.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events { received(batch) }
  }

  /// Mobile data mode reaches the resolvers, and the relays are asked again when the network comes back.
  private func follow(_ sync: any AccountSync, from first: SyncState) async {
    var before = first
    (isMobileData, isPaused) = (first.mobileData, first.paused != nil)
    for await state in await sync.states() {
      (isMobileData, isPaused) = (state.mobileData, state.paused != nil)
      if state.resolveNetwork != before.resolveNetwork {
        source.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      if before.paused == .networkPathDown, state.paused != .networkPathDown { begin() }
      before = state
    }
  }

  /// Work of this run: it ends with it.
  func start(_ work: @escaping @MainActor () async -> Void) {
    lastTask += 1
    let number = lastTask
    tasks[number] = Task {
      await work()
      tasks[number] = nil
    }
  }

  private func endTasks() {
    for task in tasks.values { task.cancel() }
    wake?.cancel()
    (sync, walk, wake) = (nil, nil, nil)
    (tasks, isReading, unread) = ([:], false, [])
    firstAnswersCame()
  }

  func isCurrent(_ sync: any AccountSync) -> Bool { self.sync === sync && !Task.isCancelled }

  // MARK: The store

  /// What the store took. A page of replies comes in many batches: those that come while one is read wait together.
  private func received(_ batch: [Event]) {
    unread += batch
    guard !isReading else { return }
    isReading = true
    start { [self] in
      while !unread.isEmpty, !Task.isCancelled {
        let batch = unread
        unread = []
        guard source.touches(batch) else { continue }
        source.noteDeletions(in: batch)
        await reload()
      }
      if !Task.isCancelled { isReading = false }
    }
  }

  /// Reads the conversation from the store again.
  func reload() async {
    guard let feed else { return }
    do {
      source.take(try await feed.read(named, mutes: source.mutes, limit: walk?.limit ?? ConversationWalk.posts))
      problem = nil
    } catch {
      problem = Self.readProblem
    }
    guard !Task.isCancelled else { return }
    if let stored = source.stored { handle(.stored(stored)) }
    askForDueZaps()
  }

  private static let readProblem = String(localized: "The post could not be read from this device's store.")

  /// The account's mutes changed: what shows dims now, and collapses at the next pull.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    Task { await reload() }
  }

  /// Pull to refresh: the mutes as of now, then the relays, until those asked for the first replies answered.
  func refresh() async {
    let rules = session.refreshMutes()
    if rules.version > source.mutes.version { source.setMutes(rules) }
    await reload()
    source.settleMutes()
    guard walk != nil, problem == nil else { return }
    begin()
    await firstAnswers()
  }

  /// Asks the relays for everything the conversation lacks.
  func begin() {
    if walk == nil { walk = ConversationWalk() }
    handle(.begin)
    if let stored = source.stored { handle(.stored(stored)) }
    zapsAreDue = true
    askForDueZaps()
  }

  /// Once it is known who wrote the post.
  private func askForDueZaps() {
    guard zapsAreDue, let sync, source.openedAuthor != nil else { return }
    zapsAreDue = false
    start { await self.askForZaps(sync) }
  }
}

/// The post's zaps (docs/spec.md, "Zaps"): the receipts the store and the relays have, of which only those count that
/// the server of the author's address signed.
extension PostDetailModel {
  static func zapsSpec(of post: EventID, author: PublicKey) -> QuerySpec {
    // No coverage, as for the replies.
    var spec = QuerySpec(
      authors: [], kinds: [ZapReceipt.kind], tags: ["e": [post.hex]], pages: 10, recordsCoverage: false)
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
    guard total.amount > 0, total != zaps else { return }
    zaps = total
    rows.satoshis = total.satoshis
  }
}
