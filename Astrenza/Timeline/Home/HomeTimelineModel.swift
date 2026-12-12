import Foundation
import HomeTimeline
import NostrKit
import Observation
import QuartzCore
import RelayCore
import ResolverCore
import Resolvers
import Sync
import SyncCore

/// The Home tab's timeline for the session's home sync (decision 0002, M2b-6b): `run()` builds a `HomeTimelineSource`
/// for the sync running now, feeds it the first page and then every batch the store inserts, with the context
/// `HomeFeed` reads off the main actor, and returns when the task is cancelled (a restart starts another home sync,
/// and the view runs it again: `AccountSession.homeStarts`) or the sync's batches end. Pull-to-refresh runs the resume
/// of the sync the run lists (a restart may have stopped it) and ends once the batches it stored reached the source:
/// the sync marks their end in the feed with an empty batch (`AccountSync.storedEventsCountingMarks()`), numbered, and
/// the batches before it were handed to the source first, in order.
///
/// A newer discovery result with other follows (`AccountSession.followsSwaps`) rebuilds the timeline within the run,
/// but not while Home is on screen: only once it leaves the screen (another tab, a pushed screen, the app in the
/// background) or at the next pull to refresh (decision 0002, "Launch from the stored discovery snapshot"). Until the
/// rebuilt list replaces it, the shown one keeps working.
@MainActor @Observable
final class HomeTimelineModel {
  /// `nil` until the first page is read.
  private(set) var source: HomeTimelineSource? {
    didSet { if let source { sourceShown?(source) } }
  }
  /// Set when the store could not be read: the timeline shows what it has, and Home says so.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  /// Home is on screen: the source applies its changes once per display frame only then.
  @ObservationIgnored private var visible = false
  /// The app is in the background: Home is not on screen, whatever the tab shows.
  @ObservationIgnored private var inBackground = false
  /// The timeline shown now and what feeds it.
  @ObservationIgnored private var shown: HomeShownRun?
  /// Wakes the run for a rebuild (or the end of its feed).
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  /// The follows swaps (`AccountSession.followsSwaps`) the timeline shows or is being rebuilt for.
  @ObservationIgnored private(set) var swapsTaken = 0
  /// Timelines built and shown. Only tests read it.
  @ObservationIgnored private(set) var builds = 0
  /// Told each source as it replaces the one shown, before anything draws it. Only tests set it.
  @ObservationIgnored var sourceShown: (@MainActor (HomeTimelineSource) -> Void)?
  /// The refresh marks of the timeline shown. Only tests read it: they wait until a request waits for its mark instead
  /// of waiting for some time.
  var marks: HomeFeedMarks? { shown?.marks }
  /// A run is waiting for the reading position to be saved. Only tests read it: they wait until a new run waits for the
  /// save instead of waiting for some time.
  @ObservationIgnored private(set) var waitsForSave = false
  /// Waits for the next display frame while a rebuild waits for the shown list to come to rest (tests step it).
  @ObservationIgnored var nextFrame: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(16)) }
  /// The display time a rebuilt list's first page applies at (tests set the simulation's clock).
  @ObservationIgnored var now: @MainActor () -> Double = { CACurrentMediaTime() }
  /// Starts the shown source's display frames (frame-stepped tests step them instead).
  @ObservationIgnored var startFrames: @MainActor (HomeTimelineSource) -> Void = { $0.start() }
  #if DEBUG
    /// The simulation's mutants: a rebuild that replaces a shown timeline drops the reading position's restore; a
    /// follows swap rebuilds while Home is on screen; the rebuilt list shows before its first page applied; a rebuild
    /// replaces a list whose pull spins.
    @ObservationIgnored var dropsRestoreOnRebuild = false
    @ObservationIgnored var rebuildsFollowsAtOnce = false
    @ObservationIgnored var showsBeforeFirstPage = false
    @ObservationIgnored var rebuildsDuringPull = false
  #endif

  static let readProblem = "The timeline could not read this device's store. Relaunch the app to try again."

  init(session: AccountSession) {
    self.session = session
    session.followsSwapped = { [weak self] in self?.followsSwapped() }
  }

  func run() async {
    let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    self.wake = wake
    defer { wake.finish() }
    swapsTaken = session.followsSwaps
    var woken = wakes.makeAsyncIterator()
    while !Task.isCancelled {
      guard let run = await show(waking: wake) else { break }
      // `nil`: the task was cancelled.
      guard await woken.next() != nil, !run.feedEnded else { break }
    }
    // A restart or the closed account: the sync of the timeline shown is stopped. Its list stays until the next run's
    // replaces it, or Home goes.
    if Task.isCancelled { shown?.endFeeding() }
  }

  /// Builds the timeline for the sync's follows now and shows it in place of the one shown (a restart's, or the one a
  /// follows swap replaces), restored where that was read. `nil` when the store could not be read or the task was
  /// cancelled first.
  private func show(waking wake: AsyncStream<Void>.Continuation) async -> HomeShownRun? {
    let previous = shown
    problem = nil
    let inputs: HomeTimelineInputs
    do {
      guard let read = try await session.timelineInputs() else { return nil }
      inputs = read
    } catch {
      problem = Self.readProblem
      return nil
    }
    let feed = HomeFeed(store: inputs.store, authors: inputs.authors, positions: inputs.positions)
    let marks = HomeFeedMarks(before: inputs.marksBefore)
    let run = HomeShownRun(source: makeSource(inputs, marks: marks), feed: feed, marks: marks)
    guard let first = await build(run, replacing: previous?.source, inputs: inputs) else { return nil }
    previous?.end()
    shown = run
    source = run.source
    builds += 1
    if visible, !inBackground { startFrames(run.source) }
    run.gaps = Self.follow(inputs.sync, into: run.source, mobileData: first.mobileData)
    run.feeding = Task { [weak self] in
      await self?.feed(inputs.events, into: run)
      guard !Task.isCancelled else { return }
      run.feedEnded = true
      run.marks.end()
      wake.yield()
    }
    return run
  }

  /// Hands the store's batches to the run's source, with their context; an empty batch is a refresh mark.
  private func feed(_ events: AsyncStream<[Event]>, into run: HomeShownRun) async {
    for await batch in events {
      if batch.isEmpty {
        run.marks.markRead()
        continue
      }
      let context: [Event]
      do {
        context = try await run.feed.context(for: batch)
      } catch {
        problem = Self.readProblem
        context = []
      }
      guard !Task.isCancelled else { return }
      run.source.receive(batch, context: context)
    }
  }

  /// Fills the run's source with its first page and the reading position restored, ready to replace the timeline
  /// `shown` in one update. With a timeline shown, it is built while that list is at rest (no finger, no momentum, no
  /// pull spinning: replacing a moving list would stop it where it is), from the position saved just before, and built
  /// again when the list moved meanwhile, so the restored post lands where it was read (TL-1 b). The first page applies
  /// here, so the list never shows empty or unrestored. `nil` when the run was cancelled first (the next run shows its
  /// own).
  private func build(
    _ run: HomeShownRun, replacing shown: HomeTimelineSource?, inputs: HomeTimelineInputs
  ) async -> SyncState? {
    while true {
      while !atRest(shown) {
        await nextFrame()
        guard !Task.isCancelled else { return nil }
      }
      let position = shown?.savedPosition
      // The new run reads the position this one saves.
      await savePositionNow()
      let (page, saved) = await firstPage(run.feed)
      guard !Task.isCancelled else { return nil }
      // A run cancelled while it waited for the sync's first state shows nothing (the next run shows its own).
      let first = await Self.firstState(inputs.sync)
      guard !Task.isCancelled else { return nil }
      guard atRest(shown), shown?.savedPosition == position else { continue }
      let source = run.source
      Self.show(first, on: source)
      if let shown { source.takeGapLoads(from: shown) }
      run.resolved = Self.connect(inputs.resolvers, to: source)
      source.start(page.events, context: page.context, cut: page.cut)
      if var restore = saved {
        // A rebuild keeps the reading position's offset also when the post being read left (its author unfollowed):
        // the next post below takes its place, as for a removed anchor.
        restore.keepsOffset = shown != nil
        #if DEBUG
          if !(dropsRestoreOnRebuild && shown != nil) { source.restore(restore) }
        #else
          source.restore(restore)
        #endif
      }
      #if DEBUG
        if showsBeforeFirstPage { return first }
      #endif
      source.tick(now: now())
      return first
    }
  }

  /// The list shows no finger and no momentum, and no pull spins on it (a list not shown is at rest).
  private func atRest(_ source: HomeTimelineSource?) -> Bool {
    guard let source else { return true }
    let motion = source.growthHold?.scrollState ?? .atRest
    var pulling = source.isRefreshing
    #if DEBUG
      if rebuildsDuringPull { pulling = false }
    #endif
    return !motion.tracking && !motion.decelerating && !pulling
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

  /// The source of a run: a pull takes the follows swaps that wait (the rebuild follows once the pull ended), refreshes
  /// the sync this feed lists and waits for its own mark in this feed; a gap row's load runs the sync's fill, and the
  /// batches it stored reach the timeline shown before the load ends there (its own mark: another request's mark read
  /// meanwhile does not end the wait). A load running when a rebuild replaced the list ends on the rebuilt one.
  private func makeSource(_ inputs: HomeTimelineInputs, marks: HomeFeedMarks) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: Set(inputs.authors))
    source.refreshAction = { [weak self, sync = inputs.sync] in
      self?.takeSwaps()
      let mark = await sync.refresh()
      await marks.wait(for: mark)
    }
    source.gapLoadRequested = { [weak self, sync = inputs.sync] id, range in
      Task {
        let result = await sync.fillGap(range)
        await self?.waitForStored(result.mark)
        self?.source?.gapLoadEnded(id, failure: result.failure.map(HomeGapReason.text), gaps: result.gaps)
      }
    }
    return source
  }

  /// Returns once the timeline shown read refresh mark `mark`, or its feed ended; a rebuild meanwhile waits on the
  /// rebuilt timeline's feed.
  private func waitForStored(_ mark: Int) async {
    while let marks = shown?.marks {
      await marks.wait(for: mark)
      if shown?.marks === marks { return }
    }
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

  // MARK: - On screen

  func appeared() {
    visible = true
    if let source { startFrames(source) }
  }

  func disappeared() {
    visible = false
    source?.stop()
    savePosition()
    takeSwaps()
  }

  /// The app went to the background (true) or came back.
  func sceneChanged(background: Bool) {
    inBackground = background
    if background {
      takeSwaps()
    } else if visible, let source {
      startFrames(source)
    }
  }

  /// A newer discovery result changed the follows: rebuilt at once only when Home is not on screen; else it waits until
  /// Home leaves the screen or the next pull (a list that changes under the reader without an action of theirs would
  /// break R11).
  private func followsSwapped() {
    var atOnce = !visible || inBackground
    #if DEBUG
      atOnce = atOnce || rebuildsFollowsAtOnce
    #endif
    if atOnce { takeSwaps() }
  }

  /// Takes the follows swaps that wait: the run rebuilds once, for the newest follows.
  private func takeSwaps() {
    guard swapsTaken != session.followsSwaps else { return }
    swapsTaken = session.followsSwaps
    wake?.yield()
  }

  /// Saves the reading position of the timeline shown now (decision 0002, UX-2), off the main actor: when Home leaves
  /// the screen, when the app leaves the foreground, and before a rebuilt or restarted timeline replaces it.
  func savePosition() {
    guard let feed = shown?.feed, let position = source?.savedPosition else { return }
    Task { await feed.save(position) }
  }

  /// `savePosition()`, returning once it is saved.
  private func savePositionNow() async {
    guard let feed = shown?.feed, let position = source?.savedPosition else { return }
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
