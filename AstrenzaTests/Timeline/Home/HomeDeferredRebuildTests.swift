import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Observation
import Sync
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// A follows swap while Home is on screen (decision 0002, "Launch from the stored discovery snapshot"): Home is run as
/// its view runs it (`HomeRunDriver`), the swap waits until Home leaves the screen or the next pull, the shown list keeps
/// working until the rebuilt one replaces it, and the rebuilt list shows with its rows and its restore from its first
/// frame, its gap loads and the offset of a post being read that left. Each mutant must fail its check.
@MainActor @Suite(.serialized, .hangCap)
struct HomeDeferredRebuildTests {
  let world = HomeRebuildWorld()
  var backend: FakeBackend { world.backend }
  /// A gap between the shown posts (they are 100 s apart).
  let gap: ClosedRange<Int64> = 2_050...2_450
  var gapRow: TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }

  /// Home's tabs on a session whose home sync started, run as the view runs them, with the timeline shown (`onScreen`)
  /// or not, its frames stepped by the test.
  private func home(
    onScreen: Bool, gaps: [ClosedRange<Int64>] = [], configure: (HomeTimelineModel) -> Void = { _ in }
  ) async throws -> ShownHome {
    let store = RecordingStore(world.stored())
    backend.timelineStore = store
    let (session, sync) = try await world.homeSession()
    await sync.publish { $0.gaps = gaps }
    let tabs = AccountTabsModel(session: session)
    let model = tabs.home
    model.startFrames = { _ in }
    model.now = { 1 }
    model.nextFrame = { await Task.yield() }
    configure(model)
    if onScreen { model.appeared() }
    let driver = HomeRunDriver(tabs: tabs)
    await eventually { model.source != nil }
    let shown = try #require(model.source)
    shown.tick(now: 1)
    return ShownHome(driver: driver, sync: sync, shown: shown)
  }

  private func store(_ events: [Event], _ sync: FakeSync) async throws {
    let store = try #require(backend.timelineStore as? RecordingStore)
    store.add(events)
    await sync.store(events)
  }

  // MARK: - Waiting while Home is shown

  /// A swap while Home is shown takes nothing (`swapsTaken`) and builds nothing; it is taken when Home leaves the
  /// screen. The `rebuildsFollowsAtOnce` mutant takes it at once.
  private func swapWhileShown(atOnce mutant: Bool) async throws -> SwapOutcome {
    let started = try await home(onScreen: true) { $0.rebuildsFollowsAtOnce = mutant }
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    await world.swap(driver.tabs.session, sync)
    await sync.statesSettled()
    if mutant { await eventually { model.source !== shown } }
    return SwapOutcome(taken: model.swapsTaken, builds: model.builds, replaced: model.source !== shown)
  }

  @Test func aSwapWhileHomeIsShownDoesNotRebuildIt() async throws {
    let result = try await swapWhileShown(atOnce: false)
    #expect(result.taken == 0, "the swap was taken while Home was shown")
    #expect(result.builds == 1)
    #expect(!result.replaced)
  }

  @Test func theAtOnceMutantRebuildsUnderTheReader() async throws {
    let result = try await swapWhileShown(atOnce: true)
    #expect(result.taken == 1 && result.replaced, "the mutant waited: the check proves nothing")
  }

  /// Two swaps while Home is shown: leaving Home rebuilds once, for the newest follows (carol in, bob out).
  @Test func aSecondSwapBeforeLeavingRebuildsOnceForTheNewest() async throws {
    let started = try await home(onScreen: true)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    let session = driver.tabs.session
    await world.swap(session, sync)
    await world.swap(session, sync, to: [world.alice, world.carol])
    #expect(model.swapsTaken == 0)
    model.disappeared()
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(rebuilt.index(of: HomeTimelineSource.rowID(world.joiningNote(10).id)) != nil, "carol's posts are missing")
    #expect(rebuilt.index(of: HomeTimelineSource.rowID(world.shownNote(31).id)) == nil, "bob's posts stayed")
    #expect(model.swapsTaken == 2)
    await sync.statesSettled()
    #expect(model.builds == 2, "\(model.builds) timelines built")
    #expect(driver.runs == 1)
  }

  // MARK: - The shown list until it is replaced

  /// While the swap waits, and while the rebuild waits for a pull to end, the shown list keeps getting the store's
  /// posts and the sync's gaps (the pill, the badge and gap rows go on).
  @Test func theShownListKeepsWorkingUntilItIsReplaced() async throws {
    let started = try await home(onScreen: true)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    await world.swap(driver.tabs.session, sync)
    let top = world.note(world.alice, 9_000)
    try await store([top], sync)
    await eventually { shown.materializer.post(top.id) != nil }
    await sync.publish { $0.gaps = [gap] }
    await eventually { shown.reportedGaps == [gap] }
    await sync.setHoldRefreshes(true)
    shown.refresh()
    await eventually { await sync.heldRefreshCount == 1 }
    let later = world.note(world.bob, 9_100)
    try await store([later], sync)
    await eventually { shown.materializer.post(later.id) != nil }
    #expect(model.source === shown, "the pull's list was replaced before the pull ended")
    await sync.finishRefresh()
    await eventually { model.source !== shown }
    #expect(driver.runs == 1)
  }

  // MARK: - A rebuild during a pull

  /// A pull takes the waiting swap; the rebuild waits until the pull ended. The `rebuildsDuringPull` mutant replaces the
  /// list while it spins.
  private func pullWhileSwapWaits(mutant: Bool) async throws -> Bool {
    let frames = Recorded(0)
    let started = try await home(onScreen: true) { model in
      model.rebuildsDuringPull = mutant
      model.nextFrame = {
        frames.value += 1
        await Task.yield()
      }
    }
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    await world.swap(driver.tabs.session, sync)
    await sync.setHoldRefreshes(true)
    shown.refresh()
    await eventually { await sync.heldRefreshCount == 1 }
    #expect(model.swapsTaken == 1, "the pull did not take the swap")
    // The rebuild waits frame by frame for the list to rest, or (the mutant) replaces it.
    await eventually { frames.value > 3 || model.source !== shown }
    let replacedDuringPull = model.source !== shown
    await sync.finishRefresh()
    await eventually { model.source !== shown }
    return replacedDuringPull
  }

  @Test func aRebuildWaitsUntilThePullEnded() async throws {
    #expect(try await !pullWhileSwapWaits(mutant: false), "the list was replaced while its pull spun")
  }

  @Test func theDuringPullMutantReplacesASpinningList() async throws {
    #expect(try await pullWhileSwapWaits(mutant: true), "the mutant waited: the check proves nothing")
  }

  // MARK: - The rebuilt list's first frame

  /// What each source showed as it replaced the one shown, before anything drew it: its rows and its restore. A
  /// rebuild off screen, or at a pull on screen. `mutant`: `showsBeforeFirstPage`.
  private func firstFrame(pull: Bool, mutant: Bool = false) async throws -> (rows: Int, restore: TimelineAnchor?) {
    let seen = Recorded<[(rows: Int, restore: TimelineAnchor?)]>([])
    let started = try await home(onScreen: pull) { model in
      model.showsBeforeFirstPage = mutant
      model.sourceShown = { seen.value.append(($0.rows.count, $0.pendingRestore)) }
    }
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(world.shownNote(30).id), offset: -12)
    await world.swap(driver.tabs.session, sync)
    if pull { shown.refresh() }
    await eventually { model.source !== shown }
    return try #require(seen.value.last)
  }

  @Test(arguments: [false, true])
  func theRebuiltListShowsWithItsRowsAndItsRestore(pull: Bool) async throws {
    let first = try await firstFrame(pull: pull)
    #expect(first.rows > 0, "the rebuilt list showed empty")
    #expect(first.restore?.rowID == HomeTimelineSource.rowID(world.shownNote(30).id), "it showed unrestored")
    #expect(first.restore?.offset == -12)
  }

  @Test func theBeforeFirstPageMutantShowsAnEmptyList() async throws {
    let first = try await firstFrame(pull: false, mutant: true)
    #expect(first.rows == 0, "the mutant showed rows: the check proves nothing")
  }

  // MARK: - Gap loads and the post being read across the rebuild

  /// A gap row's load runs when the rebuild replaces the list: the rebuilt list shows it loading, and when the fill
  /// ended and what it stored arrived, the load ends there (its post shows, the gap row leaves).
  @Test func aGapLoadRunningAtTheRebuildEndsOnTheRebuiltList() async throws {
    let started = try await home(onScreen: false, gaps: [gap])
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    try #require(shown.index(of: gapRow) != nil, "no gap row shows")
    await sync.setHoldFills(true)
    shown.loadGap(gapRow)
    await eventually { await sync.heldFillCount == 1 }
    await world.swap(driver.tabs.session, sync)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(rebuilt.loadingGaps[gap.lowerBound] == gap, "the rebuilt list lost the running load")
    let filled = world.note(world.alice, 2_250)
    try await store([filled], sync)
    await sync.publish { $0.gaps = [] }
    await sync.finishFills()
    var now = 2.0
    await eventually {
      now += 1
      rebuilt.tick(now: now)
      return rebuilt.loadingGaps.isEmpty
    }
    #expect(rebuilt.index(of: HomeTimelineSource.rowID(filled.id)) != nil, "the gap's post does not show")
    #expect(rebuilt.index(of: gapRow) == nil, "the loaded gap's row stayed")
  }

  /// The post being read is bob's, and the swap unfollows bob: the next post below (carol's) takes its place at its
  /// saved offset (the removed-anchor rule), not at the ruler.
  @Test func aReadPostWhoseAuthorLeftIsReplacedAtItsOffset() async throws {
    let started = try await home(onScreen: false)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(world.shownNote(31).id), offset: -12)
    await world.swap(driver.tabs.session, sync, to: [world.alice, world.carol])
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(rebuilt.pendingRestore?.rowID == HomeTimelineSource.rowID(world.joiningNote(10).id))
    #expect(rebuilt.pendingRestore?.offset == -12, "the post taking the read post's place moved to the ruler")
  }
}

/// Runs Home as its view does (`.task(id: tabs.homeRunKey) { await tabs.runHome() }`): a new run each time the key
/// changes, the previous one cancelled.
@MainActor
final class HomeRunDriver {
  let tabs: AccountTabsModel
  private var task: Task<Void, Never>?
  private var key: Int?
  private var stopped = false
  /// The runs started.
  private(set) var runs = 0

  init(tabs: AccountTabsModel) {
    self.tabs = tabs
    follow()
  }

  private func follow() {
    guard !stopped else { return }
    let key = withObservationTracking {
      tabs.homeRunKey
    } onChange: { [weak self] in
      Task { @MainActor in self?.follow() }
    }
    guard key != self.key else { return }
    self.key = key
    task?.cancel()
    runs += 1
    task = Task { [tabs] in await tabs.runHome() }
  }

  func stop() {
    stopped = true
    task?.cancel()
  }
}

/// A value a test's closures record into.
@MainActor
final class Recorded<Value> {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}

/// Home shown by `HomeRunDriver`, its sync, and the source it shows first.
@MainActor
struct ShownHome {
  let driver: HomeRunDriver
  let sync: FakeSync
  let shown: HomeTimelineSource
}

/// What a swap while Home is shown did: the swaps taken, the timelines built, and whether the shown one was replaced.
struct SwapOutcome {
  var taken: Int
  var builds: Int
  var replaced: Bool
}
