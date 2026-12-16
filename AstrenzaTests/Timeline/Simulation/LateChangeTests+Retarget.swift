import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A late insert below a row that is removed while the insert waits (a late removal of that row, or a gap load
/// replacing the gap row) is not lost: it moves below the nearest surviving row above, and applies when shown
/// (the pill's tap, pull-to-refresh, or its position leaving the screen). A change dropped without a batch still
/// ends a pending refresh.
extension LateChangeTests {
  /// A removal of visible row X waits, then 3 posts arrive below X: the pill's tap applies both, and the 3 posts
  /// land below the row that was above X.
  @Test func insertBelowARemovedRowAppliesOnThePillTap() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let (above, removed) = try Self.queueRemovalThenInsertBelow(sim)
    sim.store.acknowledgeNewPosts()
    sim.store.showWaitingChanges()
    sim.step(userAction: true)
    sim.idle(10)
    try Self.expectInsertBelow(above, removedRow: removed, reason: .shownByUser, in: sim)
  }

  /// The same, shown by pull-to-refresh; the refresh then ends.
  @Test func insertBelowARemovedRowAppliesOnPullToRefresh() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let (above, removed) = try Self.queueRemovalThenInsertBelow(sim)
    sim.controller.refreshControlDidTrigger()
    sim.step(userAction: true)
    sim.idle(10)
    try Self.expectInsertBelow(above, removedRow: removed, reason: .shownByUser, in: sim)
    #expect(!sim.controller.refreshPending, "the refresh did not end")
  }

  /// The same, applied when a drag takes X off screen.
  @Test func insertBelowARemovedRowAppliesWhenScrolledOffScreen() throws {
    let sim = Self.placed(Self.anchor, offset: 0)
    defer { sim.tearDown() }
    let (above, removed) = try Self.queueRemovalThenInsertBelow(sim)
    sim.begin("drag X off screen", moving: true)
    sim.momentum.isTracking = true
    var frames = 0
    while sim.store.waitingLateCount > 0 && frames < 200 {
      sim.step(scroll: 6)
      frames += 1
    }
    sim.momentum.isTracking = false
    sim.idle(10)
    try Self.expectInsertBelow(above, removedRow: removed, reason: .offScreen, in: sim)
  }

  /// A late insert below the gap row waits on screen; the gap loads (replacing the gap row): the insert moves
  /// below the row above the gap, still on screen, keeps waiting, and applies on the pill's tap.
  @Test func insertBelowALoadedGapAppliesOnThePillTap() throws {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let store = sim.store
    let gap = try #require(store.gapID)
    let gapIndex = try #require(store.index(of: gap))
    let above = store.rows[gapIndex - 1].id
    // The row above the gap is the anchor, so the gap load keeps it on screen, and the gap row below it.
    Self.place(sim, above, offset: 0)
    sim.begin("late insert below the gap row", moving: false)
    store.enqueue(.insertLate(after: gap, count: 2), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 2 && store.lateLog.entry(1)?.waitedOnScreen == true, "\(sim.state())")
    store.enqueue(.loadGap(gap, count: 5), request: 2)
    sim.idle(5)
    #expect(store.gapID == nil && store.waitingLateCount == 2, "the gap did not load, or the insert was lost")
    store.showWaitingChanges()
    sim.step(userAction: true)
    sim.idle(10)
    let index = try #require(store.index(of: above))
    let inserted = store.rows[(index + 1)...(index + 2)].map(\.id.rawValue)
    #expect(inserted.allSatisfy { $0.hasPrefix("l") }, "not below the row above the gap: \(inserted)")
    #expect(store.lateLog.entry(1)?.reason == .shownByUser && store.waitingLateCount == 0)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A refresh pending while a late removal waits; the removal's row (the gap row) goes away with the gap load,
  /// so the removal is dropped without a batch. The refresh still ends.
  @Test func droppedChangeEndsAPendingRefresh() throws {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let store = sim.store
    let gap = try #require(store.gapID)
    Self.place(sim, gap, offset: 100)
    sim.begin("late removal of the gap row", moving: false)
    store.enqueue(.removeLate(gap), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 1)
    store.enqueue(.loadGap(gap, count: 5), request: 2)
    sim.step()
    sim.controller.refreshControlDidTrigger()
    #expect(sim.controller.refreshPending, "nothing waited when the refresh started")
    sim.idle(5)
    #expect(store.lateLog.entry(1)?.reason == .dropped && store.waitingLateCount == 0)
    #expect(!sim.controller.refreshPending, "the refresh did not end after the drop")
  }

  // MARK: Helpers

  /// Queues a removal of the visible row X below the anchor's next row, then a 3-post insert below X; both wait.
  /// Returns the row above X and X. The list then has one row more than before once both apply.
  static func queueRemovalThenInsertBelow(
    _ sim: ContainerSimulation
  ) throws -> (above: TimelineRowID, removed: TimelineRowID) {
    let store = sim.store
    let above = try #require(row(after: anchor, in: sim))
    let removed = try #require(row(after: above, in: sim))
    sim.begin("late removal of X, then an insert below X", moving: false)
    store.enqueue(.removeLate(removed), request: 1)
    store.enqueue(.insertLate(after: removed, count: 3), request: 2)
    sim.idle(10)
    #expect(store.waitingLateCount == 4 && store.index(of: removed) != nil, "a change applied on screen")
    return (above, removed)
  }

  /// X is gone, the 3 posts sit right below `above`, both changes ended for `reason`, and nothing moved.
  static func expectInsertBelow(
    _ above: TimelineRowID, removedRow: TimelineRowID, reason: LateChangeLog.Reason, in sim: ContainerSimulation
  ) throws {
    let store = sim.store
    #expect(store.index(of: removedRow) == nil, "X was not removed")
    let index = try #require(store.index(of: above))
    let below = store.rows[(index + 1)...(index + 3)].map(\.id.rawValue)
    #expect(below.allSatisfy { $0.hasPrefix("l") }, "the insert was lost or misplaced: \(below)")
    #expect(store.lateLog.entry(1)?.reason == reason && store.lateLog.entry(2)?.reason == reason)
    #expect(store.waitingLateCount == 0)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }
}
