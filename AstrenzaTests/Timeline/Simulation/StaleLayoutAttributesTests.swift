import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// `TimelineStackLayout` and UIKit's cached layout attributes: a height change must invalidate every item
/// UIKit holds attributes for that it moves, however far from the viewport (run in the frame-stepped
/// container simulation).
@MainActor
@Suite(.serialized)
struct StaleLayoutAttributesTests {
  /// A row UIKit laid out earlier moves while it is far off screen (a row above it grows, compensated): when
  /// the list scrolls back, its cell is drawn at its layout frame and the next batch does not move it.
  @Test func rowThatMovedFarOffScreenIsDrawnAtItsLayoutFrameWhenItReturns() {
    let outcome = Self.returnToRowMovedOffScreen(mutant: nil)
    #expect(
      outcome.cellError.map { abs($0) < 1e-6 } == true, "cell off its layout frame by \(outcome.cellError ?? .nan)")
    #expect(outcome.violations.isEmpty, "\(outcome.violations.map(\.description))")
  }

  /// Sensitivity: invalidating only the items near the viewport (the earlier layout) leaves the returning
  /// row's cell 300 pt off its layout frame, and the next batch moves the read row by that much.
  @Test func nearOnlyInvalidationLeavesTheReturningRowStale() {
    let outcome = Self.returnToRowMovedOffScreen(mutant: .nearInvalidation)
    #expect(outcome.cellError.map { abs($0 + 300) < 1e-6 } == true, "cell error \(outcome.cellError ?? .nan)")
    #expect(outcome.violations.contains { $0.kind == .cellOffLayout })
    #expect(outcome.violations.contains { $0.kind == .anchorMoved })
  }

  /// Seed 1 without resolves: row 100 on screen, a 2500 pt drag away, +300 pt on row 99 (above row 100,
  /// which is then about 2200 pt above the viewport), a drag back, and +40 pt on row 99 again (a compensated
  /// batch that invalidates the rows near the viewport). Returns the row's cell top minus its layout top after the
  /// drag back, and the simulation's violations over the drag back and the batch.
  private static func returnToRowMovedOffScreen(
    mutant: CollectionTimelineMutant?
  ) -> (cellError: Double?, violations: [SimulationViolation]) {
    let sim = ContainerSimulation(seed: 1, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let row = store.rows[100].id
    store.requestRestore(TimelineAnchor(rowID: row, offset: 300), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    sim.momentum.isTracking = true
    for _ in 0..<50 { sim.step(scroll: 50) }
    store.enqueue(.growth(store.rows[99].id, points: 300))
    sim.step()
    sim.begin("drag back", moving: true)
    for _ in 0..<50 { sim.step(scroll: -50) }
    sim.momentum.isTracking = false
    let collectionView = sim.collectionView
    var cellError: Double?
    if let index = sim.controller.ids.firstIndex(of: row),
      let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
    {
      cellError = Double(cell.frame.minY - sim.controller.layout.top(of: index))
    }
    sim.begin("batch after the return", moving: false)
    store.enqueue(.growth(store.rows[99].id, points: 40))
    sim.idle(3)
    return (cellError, sim.violations)
  }
}
