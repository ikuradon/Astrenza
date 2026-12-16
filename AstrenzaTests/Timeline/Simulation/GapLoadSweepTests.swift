import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// TL-1 (b) for gap load-more (decision 0002, "Recorded for later milestones", M2b-6a): the post the container
/// holds when the gap loads stays within 1 pt, wherever the gap is on screen. The post below the gap is placed
/// from 60 pt above the ruler to 700 pt below it in 10 pt steps, and the gap loads at rest, during a drag and in
/// the release batch of a momentum. The held post is the container's compensation reference when the batch
/// applies, or, when that is the gap row the batch removes, the post below the gap, which takes the gap row's place
/// (decision 0002, "Removed anchor"). It must keep that offset from the ruler (plus the user's motion) in the batch's
/// frame and every frame after it (resolves are off, so only the gap load and its measuring move rows). A short timeline (400 events) keeps the many fresh lists cheap.
@MainActor
@Suite(.serialized)
struct GapLoadSweepTests {
  enum Motion: String, CaseIterable, Sendable {
    case rest
    case drag
    case momentumRelease
  }

  static let placements = Array(stride(from: -60, through: 700, by: 10))
  static let seeds: [UInt64] = [1, 2, 3, 4, 5]
  static let eventCount = 400
  static let fillCount = 30

  @Test(arguments: Motion.allCases)
  func heldPostStaysWithinOnePointForEveryGapPosition(_ motion: Motion) {
    var failures: [String] = []
    var worst = 0.0
    var survivorHeld = 0
    var placementCount = 0
    for seed in Self.seeds {
      let timeline = SyntheticTimeline(seed: seed, count: Self.eventCount)
      let measurements = GapMeasurements()
      for offset in Self.placements {
        let result = Self.run(
          timeline: timeline, measurements: measurements, survivorOffset: CGFloat(offset), motion: motion)
        placementCount += 1
        worst = max(worst, result.worst)
        if result.heldIsSurvivor { survivorHeld += 1 }
        if let failure = result.failure { failures.append("seed \(seed) at \(offset) pt: \(failure)") }
      }
    }
    print(
      "gap sweep \(motion.rawValue): \(placementCount) placements, \(failures.count) failed, "
        + "worst \(ContainerSimulation.format(worst)) pt, post below the gap held in \(survivorHeld)")
    #expect(failures.isEmpty, "\(failures.count) placements: \(failures.prefix(6))")
    // The sweep reaches the case that failed before: the gap row (or the post below it) is the held reference.
    #expect(survivorHeld >= Self.seeds.count * 3, "the post below the gap was held in only \(survivorHeld)")
  }

  struct PlacementResult {
    var worst = 0.0
    var heldIsSurvivor = false
    var failure: String?
  }

  /// One placement on a fresh list: the post below the gap at `survivorOffset` from the ruler, then the gap load.
  private static func run(
    timeline: SyntheticTimeline, measurements: GapMeasurements, survivorOffset: CGFloat, motion: Motion
  ) -> PlacementResult {
    let watch = HeldPostWatch()
    let sim = ContainerSimulation(timeline: timeline, reuseMeasurement: measurements.height) { store in
      store.resolvesEnabled = false
      // Registered before the controller's observer: sees each batch before the container applies it.
      store.addApplyObserver { batch in watch.batchWillApply(batch) }
    }
    defer { sim.tearDown() }
    watch.controller = sim.controller
    let store = sim.store
    guard let gap = store.gapID, let gapIndex = store.index(of: gap), gapIndex + 1 < store.rows.count else {
      return PlacementResult(failure: "no gap row")
    }
    let survivor = store.rows[gapIndex + 1].id
    store.requestRestore(TimelineAnchor(rowID: survivor, offset: survivorOffset), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(20)
    sim.begin("gap load \(motion.rawValue) at \(Int(survivorOffset))", moving: true)
    let setupProblem = load(gap, motion: motion, sim: sim, watch: watch)
    sim.momentum.isTracking = false
    sim.idle(5)
    var result = PlacementResult(worst: watch.worst, heldIsSurvivor: watch.held?.id == survivor)
    result.failure =
      setupProblem ?? (store.gapID != nil ? "the gap did not load" : nil)
      ?? (watch.held == nil ? "no held post recorded" : nil) ?? watch.firstFailure
      ?? (sim.violations.isEmpty ? nil : sim.violations.prefix(2).map(\.description).joined(separator: "; "))
    return result
  }

  /// Loads the gap in `motion` and steps the frames after it, checking the held post in each. Returns a setup
  /// problem, if any.
  private static func load(_ gap: TimelineRowID, motion: Motion, sim: ContainerSimulation, watch: HeldPostWatch)
    -> String?
  {
    let store = sim.store
    let load = { store.enqueue(.loadGap(gap, count: fillCount), request: 1) }
    var problem: String?
    var frames: [(scroll: CGFloat, before: () -> Void)] = []
    switch motion {
    case .rest:
      frames = [(0, load)] + Array(repeating: (0, {}), count: 20)
    case .drag:
      sim.momentum.isTracking = true
      frames = Array(repeating: (1, {}), count: 4) + [(1, load)] + Array(repeating: (1, {}), count: 12)
    case .momentumRelease:
      sim.momentum.isTracking = true
      for _ in 0..<3 { sim.step(scroll: 2) }
      sim.momentum.isTracking = false
      sim.momentum.isDecelerating = true
      for index in 0..<8 { sim.step(scroll: 1) { if index == 2 { load() } } }
      if store.gapID != gap { problem = "the gap loaded while the list decelerated" }
      sim.momentum.isDecelerating = false
      frames = Array(repeating: (0, {}), count: 20)
    }
    for (scroll, before) in frames {
      sim.step(scroll: scroll, before: before)
      if watch.held != nil { watch.moved(by: scroll, sim: sim) }
    }
    return problem
  }
}

/// Only the offscreen fit repeats across placements. Preloading the controller's height cache would change
/// which frames replace estimates and could hide a missed compensation.
@MainActor
private final class GapMeasurements {
  private struct Key: Hashable {
    let event: SyntheticEvent
    let state: RowResolveState
    let layout: RowHeightCache.Key
    let scale: CGFloat
  }

  private var heights: [Key: CGFloat] = [:]

  func height(_ row: TimelineRowModel, layout: RowHeightCache.Key, scale: CGFloat, fit: () -> CGFloat) -> CGFloat {
    guard case .synthetic(let event) = row.content else { return fit() }
    let key = Key(event: event, state: row.state, layout: layout, scale: scale)
    if let height = heights[key] { return height }
    let height = fit()
    heights[key] = height
    return height
  }
}

/// Records the post the container holds for the gap load's batch (just before it applies) and follows it.
@MainActor
final class HeldPostWatch {
  weak var controller: CollectionTimelineController?
  /// The held post and its expected offset from the ruler.
  private(set) var held: (id: TimelineRowID, expected: CGFloat)?
  private(set) var worst = 0.0
  private(set) var firstFailure: String?

  /// Before the container applies a batch that removes rows: its compensation reference, or, when the batch removes
  /// it, the next row below it that the batch keeps, which takes the removed reference's place (decision 0002,
  /// "Removed anchor").
  func batchWillApply(_ batch: TimelineApplyBatch) {
    guard held == nil, !batch.removedIDs.isEmpty, let controller,
      let reference = controller.compensationReference(), var index = controller.indexByID[reference.id]
    else { return }
    let removed = Set(batch.removedIDs)
    guard removed.contains(reference.id) else {
      held = (reference.id, reference.offset)
      return
    }
    let anchored = index
    while index < controller.ids.count && removed.contains(controller.ids[index]) { index += 1 }
    if index == controller.ids.count {
      index = anchored - 1
      while index >= 0 && removed.contains(controller.ids[index]) { index -= 1 }
      guard index >= 0 else { return }
    }
    held = (controller.ids[index], reference.offset)
  }

  /// After a frame in which the user moved the content by `scroll` (applied before the batch, so not in the
  /// batch's frame): the held post must be at its expected offset within 1 pt.
  func moved(by scroll: CGFloat, sim: ContainerSimulation) {
    guard var held, let controller else { return }
    if !isFirstFrameChecked {
      isFirstFrameChecked = true
    } else {
      held.expected -= scroll
    }
    self.held = held
    guard let index = controller.indexByID[held.id] else {
      firstFailure = firstFailure ?? "\(held.id.rawValue) is gone"
      return
    }
    let offset = controller.layout.top(of: index) - controller.rulerY
    let deviation = Double(offset - held.expected)
    worst = max(worst, abs(deviation))
    if abs(deviation) > Double(ContainerSimulation.threshold) && firstFailure == nil {
      firstFailure =
        "\(held.id.rawValue) at \(ContainerSimulation.format(Double(offset))) pt, expected "
        + "\(ContainerSimulation.format(Double(held.expected))) (frame \(sim.frame); \(sim.state()))"
    }
  }

  private var isFirstFrameChecked = false
}
