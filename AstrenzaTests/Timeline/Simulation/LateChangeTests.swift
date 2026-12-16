import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Rule R11 (decision 0002) in the real container: a late insert or removal whose position is off screen applies
/// at once with anchor compensation; one whose position is on screen (inside the collection view's bounds),
/// including between a partly visible top row and the anchor, waits until the position is off screen, the user
/// pulls to refresh, or taps the new and waiting posts pill. Run in the frame-stepped simulation (seed 1, resolves
/// off, so only the scripted changes move rows), which checks the pinned anchor on every frame and judges every
/// applied late change against the geometry before its batch (`lateChangeOnScreen`).
@MainActor
@Suite(.serialized)
struct LateChangeTests {
  static let anchor = TimelineRowID("e00100")

  /// An insert below a visible row waits while that boundary is on screen ("N waiting" counts it); a drag that takes
  /// the boundary above the screen applies it in that frame, compensated.
  @Test func onScreenInsertWaitsUntilItsPositionLeavesTheScreen() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let below = try #require(Self.row(after: Self.anchor, in: sim))
    sim.begin("late insert on screen", moving: false)
    store.enqueue(.insertLate(after: below, count: 3), request: 1)
    sim.idle(30)
    #expect(!Self.hasLateRows(sim), "the insert applied on screen")
    #expect(store.waitingLateCount == 3 && store.lateLog.entry(1)?.waitedOnScreen == true)
    sim.begin("drag the position off screen", moving: true)
    sim.momentum.isTracking = true
    var frames = 0
    while store.lateLog.entry(1)?.endedAt == nil && frames < 120 {
      sim.step(scroll: 6)
      frames += 1
    }
    sim.momentum.isTracking = false
    sim.idle(10)
    #expect(store.lateLog.entry(1)?.reason == .offScreen, "\(String(describing: store.lateLog.entry(1)))")
    #expect(Self.hasLateRows(sim) && store.waitingLateCount == 0)
    #expect(Self.offset(below, in: sim) < 0, "applied before its position left the screen")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The top row scrolled so less than half of it shows: the next row is the anchor (R6). An insert between the two
  /// is on screen and waits; the pill's tap applies it, and the anchor stays within 1 pt.
  @Test func insertBetweenAPartlyVisibleTopRowAndTheAnchorWaitsForThePill() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let next = try #require(Self.row(after: Self.anchor, in: sim))
    Self.place(sim, Self.anchor, offset: -(Self.height(Self.anchor, in: sim) * 0.7).rounded())
    #expect(sim.controller.currentReference()?.id == next, "\(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == next, "\(sim.state())")
    sim.begin("late insert above the anchor, below a partly visible row", moving: false)
    store.enqueue(.insertLate(after: Self.anchor, count: 2), request: 1)
    sim.idle(20)
    #expect(!Self.hasLateRows(sim) && store.waitingLateCount == 2, "the insert applied on screen")
    store.acknowledgeNewPosts()
    store.showWaitingChanges()
    sim.step(userAction: true)
    sim.idle(10)
    #expect(store.lateLog.entry(1)?.reason == .shownByUser)
    #expect(Self.hasLateRows(sim) && store.waitingLateCount == 0)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A removal of a visible row at the top of the list waits; pull-to-refresh applies it. The finger pulls the
  /// list down past its top, the refresh control triggers (its `valueChanged`, while the finger is still down),
  /// and the removal applies in the next frame, compensated: the anchor follows only the finger. The control
  /// stops refreshing once nothing waits, and the list bounces back. No content inset changes.
  @Test func onScreenRemovalWaitsForPullToRefresh() throws {
    let top = TimelineRowID("e00000")
    let sim = Self.placed(top, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let removed = TimelineRowID("e00002")
    sim.begin("late removal on screen", moving: false)
    store.enqueue(.removeLate(removed), request: 1)
    sim.idle(20)
    #expect(store.index(of: removed) != nil && store.waitingLateCount == 1, "the removal applied on screen")
    let insets = sim.collectionView.contentInset
    sim.begin("pull to refresh", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<9 { sim.step(scroll: -10) }
    #expect(store.index(of: removed) != nil, "the removal applied during the pull")
    sim.controller.refreshControlDidTrigger()
    sim.step(userAction: true)
    #expect(store.index(of: removed) == nil && store.lateLog.entry(1)?.reason == .shownByUser)
    #expect(!sim.controller.refreshPending, "the refresh did not end once nothing waited")
    // The finger lifts and the list bounces back.
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    for _ in 0..<9 { sim.step(scroll: 10) }
    sim.momentum.isDecelerating = false
    sim.idle(10)
    #expect(sim.collectionView.contentInset == insets, "pull-to-refresh changed the content inset")
    #expect(abs(Self.offset(top, in: sim)) < 1e-6, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A source whose refresh is still running (a real fetch) keeps the control spinning after nothing waits any more;
  /// it ends in the first tick after the refresh ended, without a batch.
  @Test func refreshKeepsSpinningWhileTheSourceRefreshes() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let control = try #require(sim.collectionView.refreshControl, "no refresh control")
    store.isRefreshing = true
    control.beginRefreshing()
    sim.controller.refreshControlDidTrigger()
    sim.idle(5)
    #expect(store.waitingLateCount == 0 && control.isRefreshing, "the control ended while the source refreshed")
    store.isRefreshing = false
    sim.idle(1)
    #expect(!control.isRefreshing, "the control kept spinning after the refresh ended")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A change that arrives while the refresh runs (one the refresh brings) and waits on screen does not keep the
  /// control spinning: it ends in the first tick after the refresh ended, and the change keeps waiting, counted, until
  /// the pill's tap shows it, the anchor within 1 pt. Ended away from the list's top, the control is replaced.
  @Test func aChangeTheRefreshBringsWaitsAndTheRefreshStillEnds() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let control = try #require(sim.collectionView.refreshControl, "no refresh control")
    let below = try #require(Self.row(after: Self.anchor, in: sim))
    store.isRefreshing = true
    control.beginRefreshing()
    sim.controller.refreshControlDidTrigger()
    sim.idle(5)
    sim.begin("late insert on screen while the refresh runs", moving: false)
    store.enqueue(.insertLate(after: below, count: 2), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 2 && control.isRefreshing, "\(sim.state())")
    store.isRefreshing = false
    sim.idle(1)
    #expect(!control.isRefreshing, "the control kept spinning while a change the refresh brought waited")
    // It ended out of view (the list reads far from its top), where UIKit's control keeps its spinner turning: a new
    // control, not refreshing, replaces it.
    let replaced = sim.collectionView.refreshControl
    #expect(replaced != nil && replaced !== control && replaced?.isRefreshing == false, "the ended control stayed")
    #expect(store.waitingLateCount == 2 && !Self.hasLateRows(sim), "the waiting change applied on screen")
    store.showWaitingChanges()
    sim.step(userAction: true)
    sim.idle(10)
    #expect(store.lateLog.entry(1)?.reason == .shownByUser && store.waitingLateCount == 0)
    #expect(Self.hasLateRows(sim))
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The refresh control's own inset: while it refreshes UIKit adds the control's height (60 pt) to the content
  /// inset. The ruler leaves that inset out (`barInsets`), so the inset change moves no anchor: a top insert
  /// applied while the control refreshes is compensated against the same ruler, the reading position the list
  /// reports (and a relaunch would restore) stays the same row at the same offset, and the waiting insert the
  /// refresh shows applies with the anchor within 1 pt on every frame. (With the ruler at the content inset the
  /// reported position moved to the next row, 60 pt off.)
  @Test func refreshControlInsetMovesNoAnchor() throws {
    let sim = Self.placed(Self.anchor, offset: -20)
    defer { sim.tearDown() }
    let store = sim.store
    let control = try #require(sim.collectionView.refreshControl, "no refresh control")
    let below = try #require(Self.row(after: Self.anchor, in: sim))
    sim.begin("late insert on screen", moving: false)
    store.enqueue(.insertLate(after: below, count: 2), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 2)
    let before = Self.offset(Self.anchor, in: sim)
    let reading = try #require(store.readingAnchor)
    let inset = sim.collectionView.adjustedContentInset.top
    sim.begin("refresh", moving: false)
    control.beginRefreshing()
    let refreshingInset = sim.collectionView.adjustedContentInset.top
    sim.step { store.enqueue(.insertAtTop(count: 3), request: 2) }
    let refreshing = try #require(store.readingAnchor)
    #expect(
      refreshing.rowID == reading.rowID && abs(refreshing.offset - reading.offset) < 1e-6,
      "the reported position moved while refreshing: \(reading) -> \(refreshing)")
    sim.controller.refreshControlDidTrigger()
    sim.step(userAction: true)
    #expect(store.lateLog.entry(1)?.reason == .shownByUser && !control.isRefreshing)
    sim.idle(10)
    #expect(refreshingInset > inset, "beginRefreshing added no inset: \(inset) -> \(refreshingInset)")
    #expect(abs(Self.offset(Self.anchor, in: sim) - before) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// Inserts and removals above and below the screen apply in the first frame, compensated: the anchor stays within
  /// 1 pt.
  @Test func offScreenInsertsAndRemovalsApplyAtOnce() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let index = try #require(store.index(of: Self.anchor))
    let rows = store.rows.map(\.id)
    sim.begin("late changes off screen", moving: false)
    sim.step {
      store.enqueue(.insertLate(after: rows[index - 6], count: 4), request: 1)
      store.enqueue(.removeLate(rows[index - 8]), request: 2)
      store.enqueue(.insertLate(after: rows[index + 30], count: 2), request: 3)
      store.enqueue(.removeLate(rows[index + 32]), request: 4)
    }
    #expect(sim.frameBatches.map(\.requestIDs) == [[1, 2, 3, 4]], "\(sim.frameBatches.map(\.requestIDs))")
    sim.idle(20)
    for request in 1...4 {
      let entry = store.lateLog.entry(request)
      #expect(
        entry?.reason == .offScreen && entry?.waitedOnScreen == false,
        "request \(request): \(String(describing: entry))")
    }
    #expect(store.index(of: rows[index - 8]) == nil && store.index(of: rows[index + 32]) == nil)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// During a fling every late change waits, off screen too (decision 0002 "Hold"). When the list stops, the one
  /// off screen applies in the release batch and the one then on screen keeps waiting.
  @Test func onScreenChangeKeepsWaitingAfterAFlingStops() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let store = sim.store
    let index = try #require(store.index(of: Self.anchor))
    let rows = store.rows.map(\.id)
    sim.begin("late changes during a fling", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<3 { sim.step(scroll: 4) }
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    for frame in 0..<12 {
      sim.step(scroll: 2) {
        guard frame == 2 else { return }
        store.enqueue(.insertLate(after: rows[index + 2], count: 2), request: 1)
        store.enqueue(.insertLate(after: rows[index - 10], count: 3), request: 2)
      }
    }
    #expect(store.waitingLateCount == 5, "a late change applied while the list decelerated")
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(sim.frameBatches.flatMap(\.requestIDs) == [2], "\(sim.frameBatches.map(\.requestIDs))")
    sim.idle(20)
    #expect(store.lateLog.entry(2)?.reason == .offScreen)
    #expect(store.lateLog.entry(1)?.endedAt == nil && store.waitingLateCount == 2, "the on-screen insert applied")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The `r11Ignored` mutant (every position reported off screen) applies an on-screen insert at once: the
  /// simulation's own judgement catches it.
  @Test func r11IgnoredIsCaught() throws {
    let sim = Self.placed(Self.anchor, offset: 0, mutant: .r11Ignored)
    defer { sim.tearDown() }
    let below = try #require(Self.row(after: Self.anchor, in: sim))
    sim.begin("late insert on screen", moving: false)
    sim.store.enqueue(.insertLate(after: below, count: 3), request: 1)
    sim.idle(5)
    #expect(Self.hasLateRows(sim), "the mutant held the insert")
    #expect(sim.violations.contains { $0.kind == .lateChangeOnScreen }, "\(sim.violations.map(\.description))")
  }

  // MARK: Helpers

  /// Seed 1 without resolves, `id` placed at `offset` from the ruler.
  static func placed(
    _ id: TimelineRowID, offset: CGFloat, mutant: CollectionTimelineMutant? = nil
  ) -> ContainerSimulation {
    let sim = ContainerSimulation(seed: 1, mutant: mutant) { $0.resolvesEnabled = false }
    place(sim, id, offset: offset)
    return sim
  }

  /// A jump (holds no restored reference), then settling frames.
  static func place(_ sim: ContainerSimulation, _ id: TimelineRowID, offset: CGFloat) {
    sim.beginSetup("place \(id.rawValue)")
    sim.store.requestRestore(TimelineAnchor(rowID: id, offset: offset), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
  }

  static func row(after id: TimelineRowID, in sim: ContainerSimulation) -> TimelineRowID? {
    guard let index = sim.store.index(of: id), index + 1 < sim.store.rows.count else { return nil }
    return sim.store.rows[index + 1].id
  }

  static func hasLateRows(_ sim: ContainerSimulation) -> Bool {
    sim.store.rows.contains { $0.id.rawValue.hasPrefix("l") }
  }

  static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return 0 }
    return sim.controller.layout.heights[index]
  }

  /// The row's laid-out top minus the ruler (also for rows off screen).
  static func offset(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return .nan }
    return sim.controller.layout.top(of: index) - sim.controller.rulerY
  }
}
