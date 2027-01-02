import HomeTimeline
import NostrKit
import Observation
import RelayCore
import ResolverCore
import Sync
import SyncCore
import TimelineSources

/// The posts the account bookmarked, or those it reacted to (docs/spec.md, "Profile"), on a page over its profile: what
/// this device knows of them, then what the account's relays do. Everything is listed from the store.
@MainActor @Observable
final class CollectedPostsModel {
  let collection: PostCollection
  let source: CollectedPostsSource
  /// What the row under the posts says.
  private(set) var end = TimelineEnd.loading
  private(set) var problem: String?
  /// The pulls, and what the last one came to.
  let pulls: ListPulls
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private var feed: CollectedPostsFeed?
  @ObservationIgnored private var sync: (any AccountSync)?
  @ObservationIgnored private var isMobileData = false
  @ObservationIgnored private var isReadingOn = false
  @ObservationIgnored private var question: Task<Void, Never>?
  /// A question ended, and why it brought no whole answer.
  @ObservationIgnored private var isAsked = false
  @ObservationIgnored private var failure: String?
  /// The relays have more reactions from this second on down. Older ones of this device wait for them: there may be
  /// others between them, which could not go in between rows being read.
  @ObservationIgnored private var older: Int64?
  @ObservationIgnored private var isEndShown = false
  /// How often the list went on by itself since a row came.
  @ObservationIgnored private var idle = 0

  /// So many posts are looked at in one step.
  private static let step = 20
  /// How long a step waits for the posts this device lacks: most are there much sooner, and some are nowhere.
  private static let patience = Duration.seconds(4)
  /// So often the list goes on by itself without bringing a row.
  private static let idleLimit = 3

  init(session: AccountSession, collection: PostCollection) {
    (self.session, self.collection) = (session, collection)
    pulls = ListPulls(session.pullHost)
    source = CollectedPostsSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    source.opensWarnings = { AppPreferences.shared.opensWarnings }
    session.writer.petnames.follow(source)
  }

  func run() async {
    question?.cancel()
    (feed, sync, question, failure, isAsked, older, idle) = (nil, nil, nil, nil, false, nil, 0)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = ProfileTimelineModel.readProblem
      return settleEnd()
    }
    let rules = session.mutes.rules
    source.setMutes(rules)
    let feed = CollectedPostsFeed(
      store: inputs.store, collection: collection, account: session.account, mutes: rules)
    (self.feed, problem) = (feed, nil)
    await readNames()
    await readOn()
    let first = await HomeTimelineModel.firstState(inputs.sync)
    guard !Task.isCancelled, self.feed === feed else { return }
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    (sync, isMobileData) = (inputs.sync, first.mobileData)
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let mode = Task { await self.follow(inputs.sync, from: first) }
    ask()
    let rest = Task { await self.readOn() }
    defer {
      mode.cancel()
      rest.cancel()
      resolvers?.end()
      if self.feed === feed { question?.cancel() }
    }
    for await batch in inputs.events where !batch.isEmpty { await take(batch, feed) }
  }

  /// Mobile data mode reaches the resolvers, and the relays are asked again when the network comes back.
  private func follow(_ sync: any AccountSync, from first: SyncState) async {
    var before = first
    for await state in await sync.states() {
      isMobileData = state.mobileData
      if state.resolveNetwork != before.resolveNetwork {
        source.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      if before.paused == .networkPathDown, state.paused != .networkPathDown { ask() }
      before = state
    }
  }

  // MARK: The store

  /// A batch the store inserted: something more was collected or less, or it is about a post that shows.
  private func take(_ batch: [Event], _ feed: CollectedPostsFeed) async {
    if CollectedPostsFeed.changes(collection, of: session.account, batch) {
      await readNames()
      if source.posts.isEmpty { await readOn() } else { _ = await list(source.news(Self.step)) }
      settleEnd()
    }
    let concerns = source.concerns(batch)
    guard !concerns.isEmpty, let page = try? await feed.judged(concerns), self.feed === feed else { return }
    source.receive(page)
    judgeAgain(after: page)
  }

  private func readNames() async {
    guard let read = await read({ try await $0.names() }) else { return settleEnd() }
    source.take(read.posts, hidesSome: read.hidesSome)
  }

  /// Lists the next posts. A step may bring no row at all: what it names is gone, or muted.
  private func readOn() async {
    guard !isReadingOn else { return }
    isReadingOn = true
    settleEnd()
    let before = source.posts.count
    for _ in 0..<Self.idleLimit where source.posts.count - before < Self.step / 2 {
      guard await list(source.next(Self.step, from: older)) else { break }
    }
    if source.posts.count > before { idle = 0 }
    isReadingOn = false
    settleEnd()
  }

  /// Lists these, those this device lacks once they came: a row that comes later would move the ones being read. Until
  /// the reader moved the list, the others show at once. False when there was nothing to do.
  private func list(_ step: [CollectedPost]) async -> Bool {
    guard !step.isEmpty, let stored = await posts(of: step) else { return false }
    guard !stored.missing.isEmpty else {
      source.take(stored, of: step)
      return true
    }
    if !source.isMoved { source.take(stored, of: step, isOver: false) }
    guard let sync else { return false }
    let missing = Set(stored.missing)
    await look(for: step.filter { missing.contains($0.name) }, on: sync)
    guard let found = await posts(of: step) else { return false }
    source.take(found, of: step)
    return true
  }

  private func posts(of step: [CollectedPost]) async -> CollectedPage? {
    let read = await read { try await $0.posts(named: step.map(\.name)) }
    if let read { judgeAgain(after: read.page) }
    return read
  }

  /// Returns when the lookup ended, or `patience` did. What comes after that is listed if it still may.
  private func look(for posts: [CollectedPost], on sync: any AccountSync) async {
    let hints = Dictionary(posts.map { ($0.name, $0.hints) }, uniquingKeysWith: { first, _ in first })
    let (waiting, over) = AsyncStream.makeStream(of: Void.self)
    let patience = Task {
      try? await Task.sleep(for: Self.patience)
      over.finish()
    }
    Task {
      let ended = await sync.lookUpNotes(posts.map(\.name), hints: hints, tapped: false)
      guard case .terminated = over.yield(()) else { return }
      // Nobody waited so long.
      guard !ended.found.isEmpty, self.sync === sync, let found = await self.posts(of: posts) else { return }
      source.take(found, of: posts)
    }
    for await _ in waiting { break }
    patience.cancel()
  }

  private func read<Value: Sendable>(
    _ body: (CollectedPostsFeed) async throws -> Value
  ) async -> Value? {
    guard let feed else { return nil }
    let read = try? await body(feed)
    guard self.feed === feed, !Task.isCancelled else { return nil }
    let problem = read == nil ? ProfileTimelineModel.readProblem : nil
    if problem != self.problem { self.problem = problem }
    return read
  }

  // MARK: The relays

  /// Asks for the newest list or the newest reactions, or for reactions older than those that came.
  private func ask(until pull: PullRound? = nil) {
    guard let sync else {
      pull?.hear(.ended)
      return
    }
    question?.cancel()
    failure = nil
    let spec = CollectedPostsFeed.spec(
      of: collection, by: session.account, until: pull == nil ? older : nil, isMobileData: isMobileData)
    question = Task {
      let answer = await pulls.answer(to: spec, on: sync, until: pull)
      let end = answer.end
      // Another question took over, or the page is gone.
      guard !Task.isCancelled, self.sync === sync else { return }
      failure = end.flatMap { ProfileCoverage.failure($0, grew: answer.isAnswered) }
      if failure == nil, PostDetailModel.isUnanswered(end) { failure = TimelineEnd.partlyReason }
      // Without a whole answer the same is asked for again, and what this device has shows meanwhile.
      older = failure == nil ? end?.cut : nil
      // The end may be heard before the batches it stored.
      await readNames()
      _ = await list(source.news(Self.step))
      guard !Task.isCancelled else { return }
      (question, isAsked) = (nil, true)
      pull?.hear(.ended)
      pulls.first.end()
      if pull == nil { await readOn() }
      settleEnd()
    }
    settleEnd()
  }

  // MARK: The row under the posts

  private func settleEnd() {
    let hasMore = !source.next(1, from: older).isEmpty
    let next: TimelineEnd =
      if let problem {
        .failed(problem)
      } else if isReadingOn {
        .loading
      } else if hasMore, sync != nil {
        .more
      } else if question != nil || !isAsked {
        .loading
      } else if let failure {
        .failed(failure)
      } else {
        older == nil ? .exhausted : .more
      }
    if next != end { end = next }
    goOn()
  }

  func endAppeared() {
    isEndShown = true
    goOn()
  }

  func endDisappeared() { (isEndShown, idle) = (false, 0) }

  /// The reader is at the end: what follows loads by itself, on mobile data only what this device knows of, and not
  /// for ever where nothing comes of it.
  private func goOn() {
    guard isEndShown, end == .more, idle < Self.idleLimit else { return }
    guard !isMobileData || !source.next(1, from: older).isEmpty else { return }
    idle += 1
    loadOlder()
  }

  /// The next posts this device knows of, else the relays are asked for older ones, or again.
  func loadOlder() {
    guard !isReadingOn else { return }
    if source.next(1, from: older).isEmpty {
      if question == nil { ask() }
    } else {
      Task { await readOn() }
    }
  }

  func moved() { source.isMoved = true }

  /// Pull to refresh: the mutes as of now, then the relays, and the list from its newest post on.
  func pull() async {
    guard let feed else { return }
    // In a task of its own: a list that leaves the screen cancels its pull, not the question.
    await Task {
      let pull = pulls.begin()
      let before = Set(source.posts)
      source.setMutes(session.refreshMutes())
      await judge()
      if pull.answer == nil { ask(until: pull) }
      let answer = await pull.over()
      guard self.feed === feed else { return }
      await startOver()
      pulls.end(answer, hasNew: !before.isSuperset(of: source.posts))
    }.value
  }

  private func startOver() async {
    await readNames()
    let step = source.first(Self.step)
    guard let read = await posts(of: step) else { return }
    source.restart(with: read, of: step)
    idle = 0
    Task { await readOn() }
  }

  // MARK: Mutes

  /// The account's mutes changed: what shows dims where it is, and the next pull leaves it out.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    Task { await judge() }
  }

  /// The rules may have changed while the page was read: what it brought is judged by those now.
  private func judgeAgain(after page: HomeStorePage) { if source.isOutdated(page) { Task { await judge() } } }

  private func judge() async {
    guard let feed else { return }
    if let answer = try? await feed.judge(source.muteRequest) { source.receive(answer) }
  }
}
