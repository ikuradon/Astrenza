import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Decision 0002, "Removed anchor" (owner decision): when a batch removes the anchored row, the next surviving row
/// below takes the removed row's place, so the reader keeps reading at the same place; with no surviving row below,
/// the nearest surviving row above takes it. Run in the frame-stepped simulation (seed 1, resolves off),
/// with the removals waiting on screen under R11 until the pill's tap applies them.
@MainActor
@Suite(.serialized)
struct RemovedAnchorTests {
  static let anchor = TimelineRowID("e00100")

  /// The anchored row and the row below it are removed: the row below both takes the anchored row's offset within
  /// 1 pt. The `survivorStays` mutant (the rule before) leaves it where it was, lower by both removed rows.
  @Test(arguments: [nil, CollectionTimelineMutant.survivorStays])
  func theNextSurvivingRowTakesTheRemovedRowsPlace(mutant: CollectionTimelineMutant?) throws {
    let sim = LateChangeTests.placed(Self.anchor, offset: -20, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    let next = try #require(LateChangeTests.row(after: Self.anchor, in: sim))
    let survivor = try #require(LateChangeTests.row(after: next, in: sim))
    #expect(sim.controller.currentReference()?.id == Self.anchor, "\(sim.state())")
    sim.begin("removals wait on screen", moving: false)
    store.enqueue(.removeLate(Self.anchor), request: 1)
    store.enqueue(.removeLate(next), request: 2)
    sim.idle(10)
    #expect(store.waitingLateCount == 2, "the removals did not wait")
    store.showWaitingChanges()
    sim.step(userAction: true)
    sim.idle(5)
    #expect(store.index(of: Self.anchor) == nil && store.index(of: next) == nil)
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    let offset = Self.offset(survivor, in: sim)
    if mutant == nil {
      #expect(abs(offset + 20) <= ContainerSimulation.threshold, "survivor at \(offset): \(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(offset > 100, "the mutant moved the survivor to \(offset)")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    }
  }

  /// The anchored row and every row below it are removed: with no surviving row below, the row above takes the
  /// removed row's place (keeping its own position would leave it above the ruler and the screen empty). The anchored
  /// row is the lowest one the list can place at the ruler (the content below it fills the screen) with every row below
  /// it on screen, so all the removals wait under R11 and apply in one batch at the pill's tap.
  @Test func withNoSurvivorBelowTheRowAboveTakesItsPlace() throws {
    let sim = ContainerSimulation(seed: 1, eventCount: 40) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let store = sim.store
    var anchored: TimelineRowID?
    for index in stride(from: store.rows.count - 2, to: store.rows.count - 12, by: -1) {
      let id = store.rows[index].id
      LateChangeTests.place(sim, id, offset: 0)
      let lastTop = sim.controller.layout.top(of: store.rows.count - 1)
      if sim.controller.currentReference()?.id == id, abs(Self.offset(id, in: sim)) <= ContainerSimulation.threshold,
        lastTop < sim.collectionView.bounds.maxY
      {
        anchored = id
        break
      }
    }
    let anchor = try #require(anchored, "no row could be placed at the ruler with the rows below it on screen")
    let index = try #require(store.index(of: anchor))
    let above = store.rows[index - 1].id
    let tail = store.rows[index...].map(\.id)
    #expect(!tail.contains { $0.rawValue.hasPrefix("gap") }, "the gap row is among the removed rows")
    sim.begin("the removals wait on screen", moving: false)
    for (request, id) in tail.enumerated() { store.enqueue(.removeLate(id), request: request + 1) }
    sim.idle(5)
    #expect(store.waitingLateCount == tail.count, "the removals did not all wait")
    store.showWaitingChanges()
    sim.step(userAction: true)
    #expect(tail.allSatisfy { store.index(of: $0) == nil })
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    #expect(abs(Self.offset(above, in: sim)) <= ContainerSimulation.threshold, "\(sim.state())")
    sim.idle(5)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The anchored row's removal waits on screen, then applies in the frame a scroll takes the row off screen: the row
  /// was no longer the anchor then, so the row below keeps its own place, moved only by the scroll, and the simulation
  /// expects it there rather than in the removed row's place.
  @Test func aRemovalAppliedOffScreenByAScrollMovesNoRowBelow() throws {
    let sim = LateChangeTests.placed(Self.anchor, offset: -20)
    defer { sim.tearDown() }
    let store = sim.store
    let next = try #require(LateChangeTests.row(after: Self.anchor, in: sim))
    #expect(sim.controller.currentReference()?.id == Self.anchor, "\(sim.state())")
    sim.begin("the removal waits on screen", moving: false)
    store.enqueue(.removeLate(Self.anchor), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 1, "the removal did not wait")
    let scroll = (LateChangeTests.height(Self.anchor, in: sim) + sim.controller.barInsets.top).rounded(.up)
    let before = Self.offset(next, in: sim)
    sim.begin("the scroll takes the row off screen", moving: true)
    sim.step(scroll: scroll)
    #expect(store.index(of: Self.anchor) == nil, "the removal did not apply off screen")
    #expect(sim.anchorRemovals == 0, "the simulation saw an anchored row removed")
    let after = Self.offset(next, in: sim)
    #expect(abs(after - (before - scroll)) <= ContainerSimulation.threshold, "\(after), not \(before - scroll)")
    sim.idle(5)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The row's laid-out top minus the ruler.
  static func offset(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return .nan }
    return sim.controller.layout.top(of: index) - sim.controller.rulerY
  }
}
