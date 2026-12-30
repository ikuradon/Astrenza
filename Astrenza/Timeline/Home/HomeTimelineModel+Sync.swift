import Foundation
import HomeTimeline
import ResolverCore
import Resolvers
import Sync
import SyncCore
import TimelineSources

// What a run of `HomeTimelineModel` gives its source: the first page and the restore, the sync's states and the
// resolvers.
extension HomeTimelineModel {
  /// Applies the first window, the sync's first state and the restore to the run's source, and connects its resolvers.
  /// A rebuild of the same sync takes over the gap loads running on the list it replaces; a restart's does not: those
  /// loads belong to the sync it stopped.
  func fill(
    _ run: HomeShownRun, with read: (window: HomeStoreWindow, saved: HomeRestore?), first: SyncState,
    replacing previous: HomeShownRun?, resolvers: Resolvers?
  ) {
    let source = run.source
    let shown = previous?.source
    Self.show(first, on: source)
    if let previous, previous.sync === run.sync { source.takeGapLoads(from: previous.source) }
    run.resolved = Self.connect(resolvers, to: source)
    source.start(read.window)
    if var restore = read.saved {
      // A rebuild keeps the reading position's offset also when the post being read left (its author unfollowed):
      // the next post below takes its place, as for a removed anchor.
      restore.keepsOffset = shown != nil
      #if DEBUG
        if !(dropsRestoreOnRebuild && shown != nil) { source.restore(restore) }
      #else
        source.restore(restore)
      #endif
    }
    // A rebuild or restart while a fallback holds: the new list saves the position the fallback stands in for, as the
    // shown one does, and keeps its read marker, until the user acts; also when its first page restored nothing (a
    // restart whose read failed), whose first reported post would otherwise be saved and read.
    #if DEBUG
      if let shown, !rebuildSavesFallback { source.takeHeldPosition(from: shown) }
    #else
      if let shown { source.takeHeldPosition(from: shown) }
    #endif
    #if DEBUG
      if showsBeforeFirstPage { return }
    #endif
    source.tick(now: now())
  }

  /// Waits frame by frame until the list is at rest. False when the run was cancelled meanwhile.
  func waitForRest(_ source: HomeTimelineSource?) async -> Bool {
    while !atRest(source) {
      await nextFrame()
      guard !Task.isCancelled else { return false }
    }
    return !Task.isCancelled
  }

  /// The list shows no finger and no momentum, and no pull spins on it (a list not shown is at rest).
  func atRest(_ source: HomeTimelineSource?) -> Bool {
    guard let source else { return true }
    let motion = source.growthHold?.scrollState ?? .atRest
    var pulling = source.isRefreshing
    #if DEBUG
      if rebuildsDuringPull { pulling = false }
    #endif
    return !motion.tracking && !motion.decelerating && !pulling
  }

  /// The gap rows and the end follow the sync's state, and the resolvers and the rows its mobile data mode (R7) and
  /// whether pictures wait there, told `network` already.
  static func follow(
    _ sync: any TimelinePosts, into source: HomeTimelineSource, network told: ResolveNetwork
  ) -> Task<Void, Never> {
    Task { [weak source] in
      var network = told
      for await state in await sync.states() {
        source?.showGaps(
          state.gaps, unreachable: state.unreachableGaps, reached: state.reachedGaps, jumps: state.jumps)
        source?.setEndConditions(endConditions(state, of: source?.subject))
        if let source { tellFirst(state, source) }
        guard state.resolveNetwork != network else { continue }
        network = state.resolveNetwork
        ResolverDisplay.shared.network = network
        source?.setMobileData(network.mobileData, picturesWait: network.picturesWait)
      }
    }
  }

  /// The run's resolvers (decision 0002, "Resolvers"): the source sends them its rows' jobs in order, a box's tap in
  /// mobile data mode reaches them, and what they bring reaches the source, which applies it in its next tick.
  static func connect(_ resolvers: Resolvers?, to source: HomeTimelineSource) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    source.resolverFeed = feed
    feed.results = Task { [weak source] in
      for await results in await resolvers.results() { source?.receive(resolved: results) }
    }
    return feed
  }

  /// The sync's first state on a new source: its gaps show with the first page, and its mobile data mode holds from
  /// the first window on.
  static func show(_ first: SyncState, on source: HomeTimelineSource) {
    source.showGaps(
      first.gaps, unreachable: first.unreachableGaps, reached: first.reachedGaps, jumps: first.jumps)
    source.setEndConditions(endConditions(first, of: source.subject))
    ResolverDisplay.shared.network = first.resolveNetwork
    source.setMobileData(first.mobileData, picturesWait: first.picturesWait)
  }

  /// The sync's first state (none: an empty one).
  static func firstState(_ sync: any TimelinePosts) async -> SyncState {
    for await state in await sync.states() { return state }
    return SyncState()
  }

  /// Whom the first posts of a timeline are waited for, from the sync's state: each relay it reads, and whether that one
  /// has answered for all of its newest pages.
  private static func tellFirst(_ state: SyncState, _ source: HomeTimelineSource) {
    // A pull is asked by the finger, and says it itself.
    guard state.resuming, !source.isRefreshing else {
      source.pulls?.first.end()
      return
    }
    let answered = state.relays.filter {
      !state.resumingRelays.contains($0.key) && $0.value.resumeResults.contains(where: \.isAnswer)
    }
    source.hearFirst(RelayAnswers(asked: Set(state.plan?.relays ?? []), answered: Set(answered.keys)))
  }

  /// A pull: asks the relays, waits as long as the rule says, and then until what they sent by then has reached the
  /// source. What comes later goes in as posts of the live stream do. Without a network nobody is asked: the sync asks
  /// once there is one.
  static func pull(_ sync: any TimelinePosts, until round: PullRound, into marks: HomeFeedMarks) async {
    if round.answer == nil {
      Task {
        for await answers in await sync.pull() { round.hear(answers) }
        round.hear(.ended)
      }
    }
    await round.over()
    await marks.wait(for: await sync.markStored())
  }

  /// Returns once the timeline shown read refresh mark `mark` of `sync`, or its feed ended; a rebuild meanwhile waits
  /// on the rebuilt timeline's feed. Returns the run it read, or nil when no timeline of `sync` is shown (before, or
  /// after any wait): a restart replaced the sync, and the shown feed's marks count another sync's.
  func waitForStored(_ mark: Int, of sync: any TimelinePosts) async -> HomeShownRun? {
    while let run = shown, run.sync === sync {
      await run.marks.wait(for: mark)
      if shown === run { return run }
    }
    return nil
  }

  #if DEBUG
    /// The refresh marks the shown timeline's feed read: what a test waits for before a load's end may read them.
    var shownMarksRead: Int? { shown?.marks.read }
  #endif
}
