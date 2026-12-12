import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import ResolverCore
import Resolvers
import Sync
import SyncCore

/// The Home tab's timeline for the session's home sync (decision 0002, M2b-6b): `run()` builds a `HomeTimelineSource`
/// for the sync running now, feeds it the first page and then every batch the store inserts, with the context
/// `HomeFeed` reads off the main actor, and returns when the task is cancelled (a restart starts another home sync,
/// and the view runs it again: `AccountSession.homeStarts`). Pull-to-refresh runs the resume of the sync the run lists
/// (a restart may have stopped it) and ends once the batches it stored reached the source: the sync marks their end in the feed with an empty batch
/// (`AccountSync.storedEventsCountingMarks()`), numbered, and the batches before it were handed to the source first,
/// in order.
@MainActor @Observable
final class HomeTimelineModel {
  /// `nil` until the first page is read.
  private(set) var source: HomeTimelineSource?
  /// Set when the store could not be read: the timeline shows what it has, and Home says so.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  /// Home is on screen: the source applies its changes once per display frame only then.
  @ObservationIgnored private var visible = false
  /// The store reads of the run shown now; it also saves the reading position.
  @ObservationIgnored private var feed: HomeFeed?
  /// The refresh marks of the latest run. Only tests read it: they wait until a request waits for its mark instead of
  /// waiting for some time.
  @ObservationIgnored private(set) var marks: HomeFeedMarks?
  /// A run is waiting for the reading position to be saved. Only tests read it: they wait until a new run waits for the
  /// save instead of waiting for some time.
  @ObservationIgnored private(set) var waitsForSave = false
  /// Waits for the next display frame while a rebuild waits for the shown list to come to rest (tests step it).
  @ObservationIgnored var nextFrame: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(16)) }
  #if DEBUG
    /// The simulation's mutant: a rebuild that replaces a shown timeline drops the reading position's restore.
    @ObservationIgnored var dropsRestoreOnRebuild = false
  #endif

  static let readProblem = "The timeline could not read this device's store. Relaunch the app to try again."

  init(session: AccountSession) {
    self.session = session
  }

  func run() async {
    // The timeline shown (a restart's, or the one a newer discovery result's follows replace) stays on screen until
    // the new one replaces it in place, restored where it was read (decision 0002, M2b-L).
    let shown = source
    problem = nil
    let inputs: HomeTimelineInputs
    do {
      guard let read = try await session.timelineInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let feed = HomeFeed(store: inputs.store, authors: inputs.authors, positions: inputs.positions)
    let marks = HomeFeedMarks(before: inputs.marksBefore)
    guard let (source, first) = await build(replacing: shown, inputs: inputs, feed: feed, marks: marks) else { return }
    shown?.stop()
    self.marks = marks
    self.source = source
    self.feed = feed
    if visible { source.start() }
    let resolved = Self.connect(inputs.resolvers, to: source)
    let gaps = Self.follow(inputs.sync, into: source, mobileData: first.mobileData)
    defer {
      marks.end()
      gaps.cancel()
      resolved?.end()
    }
    for await batch in inputs.events {
      if batch.isEmpty {
        marks.markRead()
        continue
      }
      let context: [Event]
      do {
        context = try await feed.context(for: batch)
      } catch {
        problem = Self.readProblem
        context = []
      }
      source.receive(batch, context: context)
    }
    source.stop()
  }

  /// The new run's source, with its first page and the reading position restored, ready to replace the timeline
  /// `shown` in one update. With a timeline shown, it is built while that list is at rest (no finger, no momentum, no
  /// pull spinning: replacing a moving list would stop it where it is), from the position saved just before, and built
  /// again when the list moved meanwhile, so the restored post lands where it was read (TL-1 b). `nil` when the run was
  /// cancelled first (the next run shows its own).
  private func build(
    replacing shown: HomeTimelineSource?, inputs: HomeTimelineInputs, feed: HomeFeed, marks: HomeFeedMarks
  ) async -> (HomeTimelineSource, SyncState)? {
    while true {
      while !Self.atRest(shown) {
        await nextFrame()
        guard !Task.isCancelled else { return nil }
      }
      let position = shown?.savedPosition
      // The new run reads the position this one saves.
      await savePositionNow()
      let (page, restore) = await firstPage(feed)
      guard !Task.isCancelled else { return nil }
      let source = Self.source(inputs, marks: marks)
      // A run cancelled while it waited for the sync's first state shows nothing (the next run shows its own).
      let first = await Self.firstState(inputs.sync)
      guard !Task.isCancelled else { return nil }
      guard Self.atRest(shown), shown?.savedPosition == position else { continue }
      Self.show(first, on: source)
      source.start(page.events, context: page.context, cut: page.cut)
      #if DEBUG
        if let restore, !(dropsRestoreOnRebuild && shown != nil) { source.restore(restore) }
      #else
        if let restore { source.restore(restore) }
      #endif
      return (source, first)
    }
  }

  /// The list shows no finger and no momentum, and no pull spins on it (a list not shown is at rest).
  private static func atRest(_ source: HomeTimelineSource?) -> Bool {
    guard let source else { return true }
    let motion = source.growthHold?.scrollState ?? .atRest
    return !motion.tracking && !motion.decelerating && !source.isRefreshing
  }

  /// The gap rows follow the sync's gaps, and the resolvers and the rows its mobile data mode (R7), told `mobileData`
  /// already.
  private static func follow(
    _ sync: any AccountSync, into source: HomeTimelineSource, mobileData told: Bool
  ) -> Task<Void, Never> {
    Task { [weak source] in
      var mobileData = told
      for await state in await sync.states() {
        source?.showGaps(state.gaps)
        guard state.mobileData != mobileData else { continue }
        mobileData = state.mobileData
        ResolverDisplay.shared.mobileData = mobileData
        source?.setMobileData(mobileData)
      }
    }
  }

  /// The source of a run: a pull refreshes the sync this feed lists and waits for its own mark in this feed; a gap
  /// row's load runs the sync's fill, and the batches it stored reach the source before the load ends (its own mark:
  /// another request's mark read meanwhile does not end the wait).
  private static func source(_ inputs: HomeTimelineInputs, marks: HomeFeedMarks) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: Set(inputs.authors))
    source.refreshAction = { [sync = inputs.sync] in
      let mark = await sync.refresh()
      await marks.wait(for: mark)
    }
    source.gapLoadRequested = { [sync = inputs.sync, weak source] id, range in
      Task {
        let result = await sync.fillGap(range)
        await marks.wait(for: result.mark)
        source?.gapLoadEnded(id, failure: result.failure.map(HomeGapReason.text), gaps: result.gaps)
      }
    }
    return source
  }

  /// The run's resolvers (decision 0002, "Resolvers"): the source sends them its rows' jobs in order, a box's tap in
  /// mobile data mode reaches them, and what they bring reaches the source, which applies it in its next tick.
  private static func connect(_ resolvers: Resolvers?, to source: HomeTimelineSource) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    source.resolverFeed = feed
    ResolverDisplay.shared.tap = { [weak source] job in source?.resolverFeed?.send(.tapped(job)) }
    feed.results = Task { [weak source] in
      for await results in await resolvers.results() { source?.receive(resolved: results) }
    }
    return feed
  }

  /// The sync's first state on a new source: its gaps show with the first page, and its mobile data mode holds from
  /// the first window on.
  private static func show(_ first: SyncState, on source: HomeTimelineSource) {
    source.showGaps(first.gaps)
    ResolverDisplay.shared.mobileData = first.mobileData
    source.setMobileData(first.mobileData)
  }

  /// The sync's first state (none: an empty one).
  private static func firstState(_ sync: any AccountSync) async -> SyncState {
    for await state in await sync.states() { return state }
    return SyncState()
  }

  /// The first page with the saved reading position to restore; a page that cannot be read is empty.
  private func firstPage(_ feed: HomeFeed) async -> (HomeStorePage, HomeRestore?) {
    do {
      return try await feed.restoringFirstPage()
    } catch {
      problem = Self.readProblem
      return (HomeStorePage(events: [], context: [], cut: false), nil)
    }
  }

  func appeared() {
    visible = true
    source?.start()
  }

  func disappeared() {
    visible = false
    source?.stop()
    savePosition()
  }

  /// Saves the reading position of the timeline shown now (decision 0002, UX-2), off the main actor: when Home leaves
  /// the screen, when the app leaves the foreground, and before a restarted sync's timeline replaces it.
  func savePosition() {
    guard let feed, let position = source?.savedPosition else { return }
    Task { await feed.save(position) }
  }

  /// `savePosition()`, returning once it is saved.
  private func savePositionNow() async {
    guard let feed, let position = source?.savedPosition else { return }
    waitsForSave = true
    defer { waitsForSave = false }
    await feed.save(position)
  }
}

/// Why a gap row's load failed, in a few words (UX-3).
enum HomeGapReason {
  static func text(_ stop: RangeStop) -> String { text(failure(stop)) }

  /// The failure a stop shows (the real-data replay's recorder maps stops the same way).
  static func failure(_ stop: RangeStop) -> HomeGapFailure {
    switch stop {
    case .paused(.networkPathDown): .noConnection
    case .paused(.background): .background
    case .stalled(.unreachable): .unreachable
    case .stalled(.silent), .timeLimit: .silent
    case .stalled(.auth): .auth
    case .stalled(.refused), .cannotServe: .refused
    case .stalled(.saturatedSecond): .saturated
    case .stalled(.relayHasMore), .stalled(.pageBudget), .stalled(.limitsChanged), .replanned: .incomplete
    }
  }

  static func text(_ failure: HomeGapFailure) -> String {
    switch failure {
    case .noConnection: String(localized: "No connection")
    case .background: String(localized: "Paused in the background")
    case .unreachable: String(localized: "A relay could not be reached")
    case .silent: String(localized: "A relay did not answer in time")
    case .auth: String(localized: "A relay asks to sign in")
    case .refused: String(localized: "A relay refused to send them")
    case .saturated: String(localized: "Too many posts at one time to load")
    case .incomplete: String(localized: "Could not load all of them")
    }
  }
}

/// The refresh marks one run of `HomeTimelineModel` read from its feed (every batch before one was handed to the
/// source), by number (`StoredEvents`), and the requests waiting for theirs. Per run: a cancelled run that is still
/// reading a batch's context when the next run starts ends only its own feed.
@MainActor
final class HomeFeedMarks {
  /// The number of the last mark read: the feed lists the marks after `before`.
  private(set) var read: Int
  private var waiters: [(mark: Int, continuation: CheckedContinuation<Void, Never>)] = []
  /// The requests waiting for their mark now.
  var waitingCount: Int { waiters.count }
  /// The feed ended (the run was cancelled or the sync stopped): no mark comes any more.
  private var ended = false

  init(before: Int) {
    read = before
  }

  /// Returns once the feed read mark `mark` (or ended).
  func wait(for mark: Int) async {
    guard !ended, read < mark else { return }
    await withCheckedContinuation { waiters.append((mark, $0)) }
  }

  func markRead() {
    read += 1
    let ready = waiters.filter { read >= $0.mark }
    waiters.removeAll { read >= $0.mark }
    for waiter in ready { waiter.continuation.resume() }
  }

  func end() {
    ended = true
    let released = waiters
    waiters = []
    for waiter in released { waiter.continuation.resume() }
  }
}

/// Sends a home timeline's inputs to its resolvers in the order the source made them (one task forwards them), and
/// ends them with the run.
@MainActor
final class ResolversFeed: HomeResolverFeed {
  private let resolvers: Resolvers
  private let continuation: AsyncStream<ResolveScheduler.Input>.Continuation
  private let forwarding: Task<Void, Never>
  /// Reads the resolvers' results into the source.
  var results: Task<Void, Never>?

  init(_ resolvers: Resolvers) {
    self.resolvers = resolvers
    let (stream, continuation) = AsyncStream.makeStream(of: ResolveScheduler.Input.self)
    self.continuation = continuation
    forwarding = Task {
      for await input in stream { await resolvers.send(input) }
    }
  }

  func send(_ input: ResolveScheduler.Input) {
    continuation.yield(input)
  }

  /// The run ended: no input goes out any more, and every job ends.
  func end() {
    continuation.finish()
    results?.cancel()
    forwarding.cancel()
    Task { [resolvers] in await resolvers.stop() }
  }
}
