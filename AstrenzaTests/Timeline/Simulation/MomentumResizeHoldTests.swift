import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The momentum hold covers every change that resizes a row, not only growth (owner decision Q1): an expand
/// enqueued while the list decelerates, a Dynamic Type change and a width change wait for the end of the
/// momentum and apply, compensated, in the frame it ends. The first measurement of a row coming near the
/// viewport is not held: it never changes a height a row was shown with. Run in the frame-stepped container
/// simulation (seed 1, resolves off, so only the scripted change resizes a row).
@MainActor
@Suite(.serialized)
struct MomentumResizeHoldTests {
  // MARK: Expand

  /// Review replay: `e00112` restored 30 pt below the ruler, the list coasting, and `.expand(e00112)` enqueued
  /// in a frame that scrolls 1 pt. The expand is held (no height change while decelerating) and applies, alone
  /// in one release batch, in the frame the list stops.
  @Test func expandWhileCoastingIsHeldUntilTheListStops() {
    let outcome = Self.expandWhileCoasting(endedByTouch: false)
    #expect(outcome.heldAfterEnqueue == 1, "the expand was not held")
    #expect(outcome.heightWhileCoasting == outcome.heightBefore, "the row resized while decelerating")
    #expect(outcome.heightAfterRelease > outcome.heightBefore + 1, "the expand did not apply at the stop")
    #expect(outcome.release?.reason == .stopped)
    #expect(outcome.release?.state == GrowthHoldScrollState(decelerating: false, tracking: false))
    #expect(outcome.releaseBatches == 1)
    #expect(outcome.violations.isEmpty, "\(outcome.violations.map(\.description))")
  }

  /// The same expand, ended by a touch: released in the touch frame (the list may still report decelerating).
  @Test func expandWhileCoastingIsReleasedByATouch() {
    let outcome = Self.expandWhileCoasting(endedByTouch: true)
    #expect(outcome.heldAfterEnqueue == 1, "the expand was not held")
    #expect(outcome.heightWhileCoasting == outcome.heightBefore, "the row resized while decelerating")
    #expect(outcome.heightAfterRelease > outcome.heightBefore + 1, "the expand did not apply at the touch")
    #expect(outcome.release?.reason == .touch)
    #expect(outcome.release?.state == GrowthHoldScrollState(decelerating: true, tracking: true))
    #expect(outcome.releaseBatches == 1)
    #expect(outcome.violations.isEmpty, "\(outcome.violations.map(\.description))")
  }

  private struct ExpandOutcome {
    var heldAfterEnqueue = 0
    var heightBefore: CGFloat = 0
    var heightWhileCoasting: CGFloat = 0
    var heightAfterRelease: CGFloat = 0
    var release: GrowthHoldLog.Release?
    var releaseBatches = 0
    var violations: [SimulationViolation] = []
  }

  private static func expandWhileCoasting(endedByTouch: Bool) -> ExpandOutcome {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let row = TimelineRowID("e00112")
    sim.store.requestRestore(TimelineAnchor(rowID: row, offset: 30), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    var outcome = ExpandOutcome()
    outcome.heightBefore = layoutHeight(row, in: sim)
    sim.begin("expand while coasting", moving: true)
    sim.momentum.isDecelerating = true
    sim.step(scroll: 1) { sim.store.enqueue(.expand(row), request: 1) }
    outcome.heldAfterEnqueue = sim.store.heldGrowthCount
    for _ in 0..<20 { sim.step(scroll: 1) }
    outcome.heightWhileCoasting = layoutHeight(row, in: sim)
    let releases = sim.store.holdLog.releases.count
    if endedByTouch {
      sim.momentum.isTracking = true
    } else {
      sim.momentum.isDecelerating = false
    }
    sim.step()
    outcome.releaseBatches = sim.frameBatches.filter { $0.heightChanges.keys.contains(row) }.count
    outcome.release = sim.store.holdLog.releases.dropFirst(releases).first
    outcome.heightAfterRelease = layoutHeight(row, in: sim)
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = false
    sim.idle(5)
    outcome.violations = sim.violations
    return outcome
  }

  // MARK: Dynamic Type and width

  /// A Dynamic Type change while the list coasts keeps every row's height and the cells' size until the list
  /// stops; the rebuild then applies in the stop frame with the anchor in place.
  @Test func dynamicTypeChangeWhileCoastingWaitsForTheStop() {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let controller = sim.controller
    Self.settle(sim, at: 100)
    let anchor = sim.topAnchor()?.frame.rowID
    sim.begin("dynamic type while coasting", moving: true)
    sim.momentum.isDecelerating = true
    sim.step(scroll: 2) { controller.update(dynamicTypeSize: .xxxLarge, activation: .none) }
    #expect(controller.heldRebuild?.dynamicTypeSize == .xxxLarge, "the rebuild was not held")
    #expect(controller.dynamicTypeSize == .large, "the cells changed size while decelerating")
    let heights = sim.measuredHeights()
    for _ in 0..<15 { sim.step(scroll: 2) }
    #expect(sim.measuredHeights() == heights, "rows resized while decelerating")
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(controller.heldRebuild == nil)
    #expect(controller.dynamicTypeSize == .xxxLarge)
    #expect(controller.heightCache?.key.dynamicTypeSize == .xxxLarge)
    if let anchor, let index = controller.indexByID[anchor] {
      #expect(controller.layout.heights[index] > heights[anchor] ?? .infinity, "the rebuild did not apply")
    } else {
      Issue.record("no anchored row")
    }
    sim.idle(5)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A width change while the list coasts (the window narrows) keeps every row's height until the list stops.
  @Test func widthChangeWhileCoastingWaitsForTheStop() {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let controller = sim.controller
    Self.settle(sim, at: 100)
    sim.begin("width change while coasting", moving: true)
    sim.momentum.isDecelerating = true
    sim.step(scroll: 2) { sim.window.frame.size.width = 320 }
    #expect(controller.heldRebuild?.width == 320, "the rebuild was not held")
    let heights = sim.measuredHeights()
    for _ in 0..<15 { sim.step(scroll: 2) }
    #expect(sim.measuredHeights() == heights, "rows resized while decelerating")
    #expect(controller.heightCache?.key.width == ContainerSimulation.windowSize.width)
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(controller.heldRebuild == nil)
    #expect(controller.heightCache?.key.width == 320)
    #expect(sim.measuredHeights() != heights, "the rebuild did not apply")
    sim.idle(5)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  // MARK: First measurements

  /// Coasting over rows that were never measured (far beyond the prefetched range, both directions): rows are
  /// measured for the first time as they come within a screen of the viewport (`ensureMeasured`), every row on
  /// screen is measured before it shows, and no measured row changes height. The anchor stays exact.
  @Test(arguments: [-40.0, 40.0])
  func firstMeasurementsWhileCoastingNeverResizeAShownRow(step: Double) {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let controller = sim.controller
    Self.settle(sim, at: 2_000)
    sim.begin("coasting over unmeasured rows", moving: true)
    sim.momentum.isDecelerating = true
    var firstMeasured = 0
    var shownUnmeasured: Set<TimelineRowID> = []
    for _ in 0..<250 {
      let measured = Set(sim.measuredHeights().keys)
      sim.step(scroll: CGFloat(step))
      firstMeasured += Set(sim.measuredHeights().keys).subtracting(measured).count
      for row in sim.visibleRows() where controller.heightCache?.isMeasured(row.rowID) != true {
        shownUnmeasured.insert(row.rowID)
      }
    }
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(firstMeasured > 20, "the coast never reached unmeasured rows (\(firstMeasured) measured)")
    #expect(shownUnmeasured.isEmpty, "rows shown at an estimate: \(shownUnmeasured.map(\.rawValue).sorted())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  // MARK: Helpers

  /// Resolves off: row `index` restored 40 pt below the ruler, five idle frames.
  private static func settle(_ sim: ContainerSimulation, at index: Int) {
    sim.store.requestRestore(TimelineAnchor(rowID: sim.store.rows[index].id, offset: 40), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
  }

  private static func layoutHeight(_ row: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[row] else { return .nan }
    return sim.controller.layout.heights[index]
  }
}

/// A controller's teardown and the store's hold: the store's hold belongs to the list that installed it last.
@MainActor
@Suite(.serialized)
struct MomentumHoldOwnershipTests {
  /// Two lists on one store: the first one going away leaves the second one's hold in place.
  @Test func aControllerGoingAwayKeepsTheHoldAnotherControllerInstalled() {
    let store = TimelineStore(seed: 1, eventCount: 200, timeScale: 1, resolvesEnabled: false)
    let second = Self.controller(on: store)
    weak var first: CollectionTimelineController?
    autoreleasepool {
      let controller = Self.controller(on: store)
      controller.loadViewIfNeeded()
      first = controller
      #expect(store.growthHold === controller)
      second.loadViewIfNeeded()
      #expect(store.growthHold === second)
    }
    #expect(first == nil, "the first controller did not go away")
    #expect(store.growthHold === second, "the first controller cleared the second one's hold")
  }

  /// Items a list held are released (`detached`) in the next tick when another list replaces its hold, not left
  /// to the new list's momentum.
  @Test func itemsHeldByAReplacedListAreReleasedAtOnce() {
    let store = TimelineStore(seed: 1, eventCount: 200, timeScale: 1, resolvesEnabled: false)
    let first = Self.controller(on: store)
    first.loadViewIfNeeded()
    let coasting = ScriptedMomentum()
    coasting.isDecelerating = true
    first.momentumSource = coasting
    var time = store.currentTime
    store.tick(now: time)
    store.enqueue(.growth(store.rows[10].id, points: 30), request: 1)
    time += ContainerSimulation.frameDuration
    store.tick(now: time)
    #expect(store.heldGrowthCount == 1)
    let second = Self.controller(on: store)
    second.loadViewIfNeeded()
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    time += ContainerSimulation.frameDuration
    store.tick(now: time)
    #expect(store.heldGrowthCount == 0)
    #expect(store.holdLog.releases.last?.reason == .detached)
    #expect(batches.map(\.requestIDs) == [[1]])
    _ = first
  }

  private static func controller(on store: TimelineStore) -> CollectionTimelineController {
    CollectionTimelineController(source: store, dynamicTypeSize: .large, activation: .none, mutant: nil)
  }
}
