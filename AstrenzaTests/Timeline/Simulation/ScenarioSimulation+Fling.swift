import Foundation
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Simulated flings: a short fast drag, then a deterministic deceleration (the offset step decays by
/// UIKit's normal rate, 0.998 per millisecond) reported to the controller through the momentum seam.
extension ScenarioSimulation {
  /// Per-frame decay of the deceleration step (`UIScrollView.DecelerationRate.normal`).
  static let decay = pow(0.998, 1_000 * ContainerSimulation.frameDuration)
  /// The deceleration ends when a frame's step falls below this many points.
  static let stopSpeed = 0.25
  /// Frames the finger moves before the lift.
  static let touchFrames = 6

  /// The scenario's fling (content moves up for a negative distance). Growth lands during the deceleration:
  /// the scenario's growth above the anchor and its hold exercise (a visible row), plus one growth of a row
  /// below the viewport; and its insert exercise (a top insert). All of it must be held until the list stops,
  /// then applied in one batch.
  func fling(distance: Double, step: ScenarioStep, name: String) {
    sim.begin(name, moving: true)
    let lift = ScenarioSimulation.touchFrames
    var actions = injections(step.injectedGrowth + [step.holdExercise].compactMap { $0 }, from: lift)
    if let insert = step.insertExercise {
      actions[lift + ScenarioSimulation.frameIndex(insert.offset), default: []].append { [self] in
        sim.store.enqueue(.insertAtTop(count: insert.count), request: makeRequest())
        structure.append(.insertAtTop(count: insert.count))
        exercise.topInsertedRows += insert.count
      }
    }
    let points = Double(generator.int(in: ResolveScheduleBuilder.growthRange))
    actions[lift + ScenarioSimulation.frameIndex(generator.double(in: 0.3...0.6)), default: []].append { [self] in
      enqueueGrowth(belowViewport(rows: generator.int(in: 1...4)), points: points, label: "below the viewport")
    }
    let motion = flingMotion(fingerTravel: distance)
    momentumFrames(motion, actions: actions, touchAt: nil)
    frames(20)
  }

  /// A fling the other way that a touch ends mid-deceleration, with growth above, inside and below the
  /// viewport during it: everything held is applied in one batch in the touch frame.
  func touchFling(name: String) {
    sim.begin(name, moving: true)
    let lift = ScenarioSimulation.touchFrames
    let points = { [self] in Double(generator.int(in: ResolveScheduleBuilder.growthRange)) }
    // One growth each above the anchor, inside the viewport and below it, at frames drawn in this order.
    let growth: [(frame: Int, growth: ScriptedGrowth)] = [
      (
        lift + generator.int(in: 6...14),
        ScriptedGrowth(label: "above the anchor", points: points()) { [self] in
          target(.aboveTopAnchor(rows: generator.int(in: 1...4)))
        }
      ),
      (
        lift + generator.int(in: 6...14),
        ScriptedGrowth(label: "inside the viewport", points: points()) { [self] in
          target(.visibleBelowTopAnchor(rank: 1))
        }
      ),
      (
        lift + generator.int(in: 6...14),
        ScriptedGrowth(label: "below the viewport", points: points()) { [self] in
          belowViewport(rows: generator.int(in: 1...4))
        }
      ),
    ]
    var actions: [Int: [() -> Void]] = [:]
    for (index, item) in growth {
      actions[index, default: []].append { [self] in enqueueGrowth(item.row(), points: item.points, label: item.label) }
    }
    let motion = flingMotion(fingerTravel: generator.double(in: 300...500))
    momentumFrames(motion, actions: actions, touchAt: lift + generator.int(in: 30...45))
    frames(20)
  }

  /// Finger frames then deceleration frames, pixel aligned. The content follows the finger: negative travel
  /// (finger up) moves the content up.
  private func flingMotion(fingerTravel: Double) -> (finger: [CGFloat], coast: [CGFloat]) {
    let touch = ScenarioSimulation.touchFrames
    let perFrame = -fingerTravel / Double(touch)
    var coast: [Double] = []
    var speed = perFrame
    while abs(speed) >= ScenarioSimulation.stopSpeed {
      speed *= ScenarioSimulation.decay
      coast.append(speed)
    }
    let all = aligned(Array(repeating: perFrame, count: touch) + coast)
    return (Array(all.prefix(touch)), Array(all.dropFirst(touch)))
  }

  /// Runs the finger frames (tracking), the deceleration (coasting), and the end of the momentum: the list
  /// stops on its own, or a touch at frame `touchAt` (counted from the first finger frame) ends it. Checks
  /// the release: one batch with every held growth item, nothing released while decelerating.
  private func momentumFrames(
    _ motion: (finger: [CGFloat], coast: [CGFloat]), actions: [Int: [() -> Void]], touchAt: Int?
  ) {
    let momentum = sim.momentum
    var index = 0
    momentum.isTracking = true
    for delta in motion.finger {
      frame(scroll: delta) { run(actions, at: index) }
      index += 1
    }
    momentum.isTracking = false
    momentum.isDecelerating = true
    let held = sim.store.holdLog.held
    let releases = sim.store.holdLog.releases.count
    var heldRows: Set<TimelineRowID> = []
    for delta in motion.coast {
      if let touchAt, index >= touchAt { break }
      frame(scroll: delta) { run(actions, at: index) }
      heldRows.formUnion(sim.controller.momentum.heldRows)
      index += 1
    }
    // The end of the momentum: UIKit still reports decelerating in the frame a touch lands.
    if touchAt != nil {
      momentum.isTracking = true
    } else {
      momentum.isDecelerating = false
    }
    frame()
    let expected: GrowthHoldRelease = touchAt == nil ? .stopped : .touch
    checkRelease(expected, heldBefore: held, releasesBefore: releases, rows: heldRows)
    momentum.isDecelerating = false
    if touchAt != nil {
      frames(5)
      momentum.isTracking = false
    }
  }

  /// Everything held in this momentum was applied in the frame that ended it, in one batch, for `reason`: the
  /// held growth rows, and as many inserted rows as the held top inserts and gap loads add.
  private func checkRelease(
    _ reason: GrowthHoldRelease, heldBefore: Int, releasesBefore: Int, rows: Set<TimelineRowID>
  ) {
    let log = sim.store.holdLog
    let held = log.held - heldBefore
    let heldInserts = log.items.dropFirst(heldBefore).compactMap(\.count).reduce(0, +)
    let inserted = sim.frameBatches.reduce(0) { $0 + $1.insertedIDs.count }
    exercise.heldInsertRows += heldInserts
    let releases = Array(log.releases.dropFirst(releasesBefore))
    exercise.holds.append("\(reason.rawValue) \(held)")
    guard held > 0 else {
      sim.record(.releaseNotOneBatch, "nothing was held during the momentum")
      return
    }
    let batchRows = Set(sim.frameBatches.flatMap { $0.heightChanges.keys })
    let problems = [
      releases.count == 1 ? nil : "\(releases.count) releases",
      releases.first?.reason == reason ? nil : "reason \(releases.first?.reason.rawValue ?? "none")",
      releases.first?.count == held ? nil : "released \(releases.first?.count ?? 0) of \(held)",
      log.releasedWhileDecelerating == 0 ? nil : "\(log.releasedWhileDecelerating) released while decelerating",
      sim.store.heldGrowthCount == 0 ? nil : "\(sim.store.heldGrowthCount) still held",
      sim.frameBatches.count == 1 ? nil : "\(sim.frameBatches.count) batches in the release frame",
      rows.isSubset(of: batchRows) ? nil : "held rows missing from the release batch",
      inserted == heldInserts ? nil : "\(inserted) rows inserted at the release, \(heldInserts) held",
    ].compactMap { $0 }
    if !problems.isEmpty { sim.record(.releaseNotOneBatch, problems.joined(separator: "; ")) }
  }
}

/// A growth whose row is chosen when it is enqueued.
private struct ScriptedGrowth {
  let label: String
  let points: Double
  let row: () -> TimelineRowID?
}
