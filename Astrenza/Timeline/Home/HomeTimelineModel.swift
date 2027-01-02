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
import TimelineSources

/// The Home tab's timeline for the session's home sync (decision 0002, M2b-6b): `run()` builds a `HomeTimelineSource`
/// for the sync running now, feeds it the first page and then every batch the store inserts, with the context
/// `HomeFeed` reads off the main actor, and returns when the task is cancelled (a restart starts another home sync,
/// and the view runs it again: `AccountSession.homeStarts`) or the sync's batches end. Pull-to-refresh runs the resume
/// of the sync the run lists (a restart may have stopped it) and ends once the batches it stored reached the source:
/// the sync marks their end in the feed with an empty batch (`AccountSync.storedEventsCountingMarks()`), numbered, and
/// the batches before it were handed to the source first, in order.
///
/// A newer discovery result with other follows (`followsSwaps`) rebuilds the timeline within the run,
/// but not while Home is on screen: only once it leaves the screen (another tab, a pushed screen, the app in the
/// background) or at the next pull to refresh (decision 0002, "Launch from the stored discovery snapshot"). Until the
/// rebuilt list replaces it, the shown one keeps working. A rebuild taken when Home left that finds Home on screen
/// again replaces nothing and waits for the next leave; one that fails (the store cannot be read) keeps the shown list.
@MainActor @Observable
final class HomeTimelineModel {
  /// `nil` until the first page is read.
  private(set) var source: HomeTimelineSource? {
    didSet { if let source { sourceShown?(source) } }
  }
  /// Set when the store could not be read: the timeline shows what it has, and Home says so.
  private(set) var problem: String?
  @ObservationIgnored let session: AccountSession
  /// The user's own timeline it shows in Home's place; `nil`: Home.
  let timeline: UserTimeline?
  /// What the timeline's posts are written in, judged once while it is shown, whatever rebuilds its list.
  @ObservationIgnored private let languages = PostLanguages(guesser: DeviceLanguageGuesser())
  /// The sync of a timeline with posts of its own while it runs (`HomeTimelineModel+Own.swift`).
  var own: OwnTimelineRun?
  /// Whose posts it shows is being looked for, and there is no list yet.
  var looksForPeople = false
  /// Home is on screen: the source applies its changes once per display frame only then.
  @ObservationIgnored private var visible = false
  /// The app is in the background: Home is not on screen, whatever the tab shows.
  @ObservationIgnored private var inBackground = false
  /// The timeline shown now and what feeds it.
  @ObservationIgnored private(set) var shown: HomeShownRun?
  /// Wakes the run for a rebuild (or the end of its feed).
  @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
  /// The follows swaps (`followsSwaps`) the timeline shows or is being rebuilt for.
  @ObservationIgnored private(set) var swapsTaken = 0
  /// The rebuild that waits was taken by a pull the user started after the swap was found: it replaces the list on
  /// screen once the pull ended. Taken when Home left, it replaces the list only while Home is still off screen.
  @ObservationIgnored private var takenByPull = false
  /// Timelines built and shown. Only tests read it.
  @ObservationIgnored private(set) var builds = 0
  /// Told each source as it replaces the one shown, before anything draws it. Only tests set it.
  @ObservationIgnored var sourceShown: (@MainActor (HomeTimelineSource) -> Void)?
  /// The refresh marks of the timeline shown. Only tests read it: they wait until a request waits for its mark.
  var marks: HomeFeedMarks? { shown?.marks }
  /// A run is waiting for the reading position to be saved. Only tests read it: they wait until a new run waits for the
  /// save instead of waiting for some time.
  @ObservationIgnored var waitsForSave = false
  /// Waits for the next display frame while a rebuild waits for the shown list to come to rest (tests step it).
  @ObservationIgnored var nextFrame: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(16)) }
  /// The display time a rebuilt list's first page applies at (tests set the simulation's clock).
  @ObservationIgnored var now: @MainActor () -> Double = { CACurrentMediaTime() }
  /// Starts the shown source's display frames (frame-stepped tests step them instead).
  @ObservationIgnored var startFrames: @MainActor (HomeTimelineSource) -> Void = { $0.start() }
  /// The list it is opened beside for a moment (`HomeTimelineModel+Narrowed.swift`), and where it begins.
  @ObservationIgnored let narrowedFrom: HomeNarrowedFrom?
  @ObservationIgnored let gapsOnScreen: HomeGapsOnScreen
  #if DEBUG
    /// The simulation's mutants: a rebuild that replaces a shown timeline drops the reading position's restore; a
    /// follows swap rebuilds while Home is on screen; the rebuilt list shows before its first page applied; a rebuild
    /// replaces a list whose pull spins; a rebuild while a fallback restore holds does not carry the saved position it
    /// stands in for, so the rebuilt list saves the fallback.
    @ObservationIgnored var dropsRestoreOnRebuild = false
    @ObservationIgnored var rebuildsFollowsAtOnce = false
    @ObservationIgnored var showsBeforeFirstPage = false
    @ObservationIgnored var rebuildsDuringPull = false
    @ObservationIgnored var rebuildSavesFallback = false
    /// The gap loads whose task ended, whatever their end: what a test waits for before it judges what a load's end did.
    @ObservationIgnored private(set) var gapLoadsEnded = 0
  #endif

  static let readProblem = String(
    localized: "The timeline could not read this device's store. Relaunch the app to try again.")

  init(session: AccountSession, timeline: UserTimeline? = nil, narrowedFrom: HomeNarrowedFrom? = nil) {
    (self.session, self.timeline, self.narrowedFrom) = (session, timeline, narrowedFrom)
    gapsOnScreen = narrowedFrom?.gaps(for: timeline) ?? HomeGapsOnScreen()
  }

  func run() async {
    if let list = narrowedFrom?.list { return await run(over: list) }
    // The model that runs takes the swaps (a model whose run ended does not).
    let own = await openPosts { [weak self] in self?.followsSwapped() }
    if own != nil || timeline?.subject == nil { await runList() }
    await close(own)
  }

  func runList() async {
    let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    self.wake = wake
    defer { wake.finish() }
    swapsTaken = followsSwaps
    takenByPull = false
    var woken = wakes.makeAsyncIterator()
    var current = await show(rebuilding: nil)
    var last = current
    // `nil` from the wakes: the task was cancelled.
    while let run = current, !Task.isCancelled, await woken.next() != nil, !run.feedEnded {
      current = await show(rebuilding: run)
      last = current ?? last
    }
    // A restart, the closed account or the sync's end: nothing feeds the timeline shown any more (its sync is
    // stopped), and its resolvers end. Its list stays until the next run's replaces it, or Home goes.
    last?.endFeeding()
  }

  /// Builds the timeline for the sync's follows now and shows it in place of the one shown (a restart's, or `kept`,
  /// the one a follows swap rebuilds), restored where that was read. A rebuild reads the follows once the list is at
  /// rest and replaces it only if it may (`mayReplaceShown`); one that may not, or that cannot read the store, keeps
  /// `kept` and returns it. `nil` when the task was cancelled first, or the first timeline of the run could not be
  /// read.
  private func show(rebuilding kept: HomeShownRun?) async -> HomeShownRun? {
    let previous = shown
    if let kept {
      guard await waitForRest(kept.source) else { return nil }
      guard mayReplaceShown else { return keep(kept) }
    } else {
      problem = nil
    }
    let swaps = followsSwaps
    guard let inputs = await readInputs() else { return kept.map(keep) }
    guard !Task.isCancelled else { return nil }
    let rules = session.mutes.rules
    let feed = HomeFeed(
      store: inputs.store, authors: inputs.authors ?? [], account: session.account, mutes: rules,
      condition: timeline?.condition, languages: languages, subject: timeline?.subject, spam: await spamRules(),
      positions: narrowedFrom?.place ?? inputs.positions)
    if let moment = narrowedFrom?.moment { await feed.begin(at: moment, readAs: inputs.positions) }
    let marks = HomeFeedMarks(before: inputs.marksBefore)
    let source = makeSource(inputs, feed: feed, marks: marks, mutes: rules)
    let run = HomeShownRun(source: source, feed: feed, marks: marks, swaps: swaps, sync: inputs.sync)
    switch await build(run, replacing: previous, inputs: inputs, rebuild: kept != nil) {
    case .ready(let first):
      present(run, replacing: previous, rebuilt: kept != nil, inputs: inputs, first: first)
      return run
    case .kept: return kept.map(keep)
    case .cancelled: return nil
    }
  }

  /// The sync's timeline inputs; `nil` when the session stopped or a restart replaced the sync, or (said on Home) the
  /// store cannot be opened.
  private func readInputs() async -> HomeTimelineInputs? {
    do {
      return try await session.timelineInputs(for: timeline, own: own?.sync)
    } catch {
      problem = Self.readProblem
      return nil
    }
  }

  /// Shows the built run in place of `previous` and starts feeding it.
  private func present(
    _ run: HomeShownRun, replacing previous: HomeShownRun?, rebuilt: Bool, inputs: HomeTimelineInputs,
    first: SyncState
  ) {
    let wake = wake
    previous?.end()
    run.lacksFollowList = first.discovery.missesFollowList
    shown = run
    source = run.source
    judgeAgainIfChanged(run.source)
    swapsTaken = max(swapsTaken, run.swaps)
    takenByPull = false
    if rebuilt { problem = nil }
    builds += 1
    if visible, !inBackground { startFrames(run.source) }
    session.homeFirst.listComes(of: run.source, onScreen: visible && !inBackground)
    run.gaps = Self.follow(inputs.sync, into: run.source, network: first.resolveNetwork)
    run.feeding = Task { [weak self] in
      await self?.feed(inputs.events, into: run)
      guard !Task.isCancelled else { return }
      run.feedEnded = true
      run.marks.end()
      wake?.yield()
    }
  }

  /// Hands the store's batches to the run's source, with their context and the verdict of the mutes; an empty batch is
  /// a refresh mark.
  private func feed(_ events: AsyncStream<[Event]>, into run: HomeShownRun) async {
    for await batch in events {
      if batch.isEmpty {
        run.marks.markRead()
        continue
      }
      var read = run.feed.unread(batch)
      do {
        read = try await run.feed.judged(batch)
      } catch {
        problem = Self.readProblem
      }
      guard !Task.isCancelled else { return }
      run.source.receive(read)
    }
  }

  /// What `build` left: the source ready to replace the one shown, with the sync's first state; the shown list kept (a
  /// rebuild that may no longer replace it, or whose first page could not be read); or the run cancelled (the next run
  /// shows its own).
  private enum Built {
    case ready(SyncState)
    case kept
    case cancelled
  }

  /// Fills the run's source with its first page and the reading position restored, ready to replace the timeline
  /// `shown` in one update. With a timeline shown, it is built while that list is at rest (no finger, no momentum, no
  /// pull spinning: replacing a moving list would stop it where it is), from the position saved just before, and built
  /// again when the list moved meanwhile, so the restored post lands where it was read (TL-1 b). While a fallback restore
  /// holds on the shown list, the saved position names the post the fallback stands in for: the rebuild reads and
  /// restores what the list shows instead (`heldRebuildRestore`), so nothing moves. The first page applies here, so the
  /// list never shows empty or unrestored. A `rebuild` checks again, after its reads, that it may still replace the
  /// list, and never replaces it with a page that could not be read.
  private func build(
    _ run: HomeShownRun, replacing previous: HomeShownRun?, inputs: HomeTimelineInputs, rebuild: Bool
  ) async -> Built {
    let shown = previous?.source
    while true {
      guard await waitForRest(shown) else { return .cancelled }
      let position = shown?.savedPosition
      let placed = shown?.heldRebuildRestore
      // The new run reads the position this one saves.
      await savePositionNow()
      #if DEBUG
        let readStarted = CACurrentMediaTime()
      #endif
      let read = await firstWindow(run.feed, placing: placed, sync: inputs.sync)
      #if DEBUG
        let readEnded = CACurrentMediaTime()
      #endif
      guard !Task.isCancelled else { return .cancelled }
      // A run cancelled while it waited for the sync's first state shows nothing (the next run shows its own).
      let first = await Self.firstState(inputs.sync)
      guard !Task.isCancelled else { return .cancelled }
      guard atRest(shown), shown?.savedPosition == position, shown?.heldRebuildRestore == placed else { continue }
      if rebuild {
        guard mayReplaceShown, read != nil else { return .kept }
      }
      // Not after a failed read: a place may be saved.
      run.source.opensAtNewest = shown == nil && read?.isFirst == true
      let window = read?.window ?? HomeStoreWindow(read: HomeWindowRead(newest: [], tailUnloaded: false))
      fill(run, with: (window, read?.restore), first: first, replacing: previous, resolvers: inputs.resolvers)
      #if DEBUG
        if let read { HomeWindowTiming.applied(started: readStarted, read: readEnded, window: read.window) }
      #endif
      return .ready(first)
    }
  }

  /// A rebuild may replace the list shown while Home is off screen, or at a pull the user started after the swap was
  /// found. Taken when Home left, it would otherwise replace the list under a reader who came back (R11). A list that
  /// waited for its people is replaced at once: that is what the user opened it for.
  private var mayReplaceShown: Bool {
    var may = !visible || inBackground || takenByPull || shown?.lacksFollowList == true
    #if DEBUG
      may = may || rebuildsFollowsAtOnce
    #endif
    return may
  }

  /// The rebuild replaced nothing: the swaps it took wait again, for the next time Home leaves the screen or a pull.
  private func keep(_ run: HomeShownRun) -> HomeShownRun {
    swapsTaken = run.swaps
    takenByPull = false
    return run
  }

  /// The source of a run: a pull takes the follows swaps that wait (the rebuild follows once the pull ended), refreshes
  /// the sync this feed lists and waits for its own mark in this feed; the gap rows on screen go to the sync, in order;
  /// a gap row's load runs the sync's fill, and the batches it stored reach the timeline shown before the load ends
  /// there (its own mark: another request's mark read meanwhile does not end the wait). A load running when a rebuild
  /// replaced the list ends on the rebuilt one; one whose sync a restart replaced ends nowhere: the restarted list
  /// never took it over, its mark counts another sync's batches, and its gaps are that sync's. The scan row's page and
  /// the span's counts are read from the feed's store, never fetched: the posts between the window's stretches are
  /// stored already.
  private func makeSource(
    _ inputs: HomeTimelineInputs, feed: HomeFeed, marks: HomeFeedMarks, mutes rules: MuteRules
  ) -> HomeTimelineSource {
    let source = HomeTimelineSource(
      authors: inputs.authors.map(Set.init), account: session.account, mutes: rules,
      host: .display(pulls: session.pullHost))
    if timeline?.condition != nil || timeline?.subject?.asked != nil { source.narrows(to: timeline?.condition?.title) }
    if let subject = timeline?.subject { source.isAbout(subject) }
    source.links = session.links
    session.writer.petnames.follow(source)
    source.mutes.judge = { [weak self] in try? await feed.judge($0, spam: await self?.spamRules()) }
    source.mutes.atPull = { [session] in session.refreshMutes() }
    source.mutes.current = { [session] in session.mutes.rules }
    source.refreshAction = { [weak self, sync = inputs.sync] round in
      self?.takeSwaps(byPull: true)
      await Self.pull(sync, until: round, into: marks)
    }
    source.gapsOnScreenChanged = { [weak self, sync = inputs.sync] ranges in
      if let self { gapsOnScreen.are(ranges, in: self, of: sync) }
    }
    source.gapLoadRequested = { [weak self, sync = inputs.sync] id, range, end in
      Task {
        let result = await sync.fillGap(range, end: end)
        let shown = await self?.waitForStored(result.mark, of: sync)
        shown?.source.gapLoadEnded(
          id, failure: result.failure.map(HomeGapReason.text), gaps: result.gaps, unreachable: result.unreachable,
          cut: result.cut)
        #if DEBUG
          self?.gapLoadsEnded += 1
        #endif
      }
    }
    Self.readSpan(of: source, from: feed)
    Self.loadOlder(on: source, from: feed, sync: inputs.sync)
    return source
  }

  /// The window around the saved reading position with the position to restore (`placing`: a rebuild's restore of
  /// what the list shows while a fallback holds, read around instead); `nil` when it cannot be read or the run was
  /// cancelled. A timeline with posts of its own begins where its sync does.
  private func firstWindow(
    _ feed: HomeFeed, placing: HomeRestore?, sync: any TimelinePosts
  ) async -> HomeOpening? {
    let limit = timeline?.subject == nil ? nil : await Self.firstState(sync).homeFloor
    do {
      return try await feed.restoringWindow(placing: placing, limit: limit)
    } catch {
      if !(error is CancellationError) { problem = Self.readProblem }
      return nil
    }
  }
}

// MARK: - On screen

extension HomeTimelineModel {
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

  /// The Home tab shows `next` from now on: this list stops, whether or not the tab is on screen.
  func isReplaced(by next: HomeTimelineModel) {
    (next.visible, next.inBackground) = (visible, inBackground)
    visible = false
    source?.stop()
  }

  /// The app went to the background (true) or came back.
  func sceneChanged(background: Bool) {
    inBackground = background
    if background {
      session.homeFirst.end()
      source?.forgetPull()
      takeSwaps()
    } else if visible, let source {
      startFrames(source)
    }
  }

  /// A newer discovery result changed the follows: rebuilt at once only when Home is not on screen; else it waits until
  /// Home leaves the screen or the next pull (a list that changes under the reader without an action of theirs would
  /// break R11).
  private func followsSwapped() {
    var atOnce = !visible || inBackground || shown?.lacksFollowList == true
    #if DEBUG
      atOnce = atOnce || rebuildsFollowsAtOnce
    #endif
    if atOnce { takeSwaps() }
  }

  /// Takes the follows swaps that wait: the run rebuilds once, for the newest follows. A pull also makes a rebuild
  /// already taken its own: the user pulled after the swap was found.
  private func takeSwaps(byPull: Bool = false) {
    if byPull, swapsTaken != shown?.swaps || swapsTaken != followsSwaps { takenByPull = true }
    guard swapsTaken != followsSwaps else { return }
    swapsTaken = followsSwaps
    wake?.yield()
  }
}
