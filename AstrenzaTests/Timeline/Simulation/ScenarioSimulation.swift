import SwiftUI
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// What a seed's simulation exercised, so a clean run cannot be vacuous.
struct SimulationExercise: Equatable, Sendable {
  /// Height changes applied above / at or below the anchored row in measured frames.
  var growthAbove = 0
  var growthBelow = 0
  var topInsertedRows = 0
  var gapRowsInserted = 0
  /// Laid-out height change of the expanded row.
  var expandGrowth: Double = 0
  /// Dynamic Type phases that changed a visible row's height.
  var dynamicTypeChanges = 0
  var mutedRows = 0
  /// Scripted scroll delivered through the store, and finger travel.
  var scripted: Double = 0
  var dragged: Double = 0
  /// Momentum holds: why each ended and how many growth items it held.
  var holds: [String] = []
  /// Rows of top inserts held during a momentum and applied in its release batch.
  var heldInsertRows = 0
  /// Growth of a row more than two viewport heights above the screen before the drag back over it.
  var farGrowth = 0
  /// Late changes (rule R11) applied at once off screen, and those still waiting on screen at the phase end.
  var lateApplied = 0
  var lateWaiting = 0
  /// Restored row's offset error in the first laid-out frame (points), `nil` when not restored.
  var restoreError: Double?

  var summary: String {
    let restore = restoreError.map { ContainerSimulation.format($0) } ?? "none"
    return
      "growth above \(growthAbove) below \(growthBelow), inserts \(topInsertedRows), gap \(gapRowsInserted), "
      + "expand \(ContainerSimulation.format(expandGrowth)), dynamicType \(dynamicTypeChanges), muted \(mutedRows), "
      + "scripted \(ContainerSimulation.format(scripted)), drag \(ContainerSimulation.format(dragged)), "
      + "holds [\(holds.joined(separator: ", "))], held inserts \(heldInsertRows), far growth \(farGrowth), "
      + "late applied \(lateApplied) waiting \(lateWaiting), restore error \(restore)"
  }
}

/// The result of one seed.
struct SimulationResult: Sendable {
  let seed: UInt64
  let mutant: String
  let violations: [SimulationViolation]
  let maxDeviation: [String: Double]
  let exercise: SimulationExercise
  let frames: Int

  /// One line per seed, identical on every run of the same build.
  var summary: String {
    let deviations = maxDeviation.sorted { $0.key < $1.key }.map { "\($0.key)=\(ContainerSimulation.format($0.value))" }
    return
      "simulation seed \(seed) mutant \(mutant): \(violations.count) violations, \(frames) frames; "
      + "max deviation \(deviations.joined(separator: " ")); \(exercise.summary)"
  }
}

/// Runs every step of a seed's full synthetic scenario (`SpikeScenario`) through `ContainerSimulation`, plus a
/// fling that a touch ends and a relaunch restore. Growth is not gated by placement: every growth the
/// scenario and the resolves produce applies wherever its row is, so the container must keep the anchor for
/// growth above, inside and below the viewport.
@MainActor
final class ScenarioSimulation {
  let seed: UInt64
  let mutant: CollectionTimelineMutant?
  let scenario: SpikeScenario
  private let timeline: SyntheticTimeline
  var sim: ContainerSimulation
  var exercise = SimulationExercise()
  /// Structural mutations in order, replayed by the relaunch (as the app's checkpoint does).
  var structure: [TimelineMutation] = []
  /// Draws of the simulation's own additions (below-viewport growth, the touch fling), separate from the
  /// scenario's generator.
  var generator: SeededGenerator
  private var nextRequest = 0

  init(seed: UInt64, mutant: CollectionTimelineMutant? = nil) {
    self.seed = seed
    self.mutant = mutant
    scenario = SpikeScenario(seed: seed, kind: .full, timeScale: 1)
    timeline = SyntheticTimeline(seed: seed)
    sim = ContainerSimulation(timeline: timeline, mutant: mutant, prepare: { _ in })
    generator = SeededGenerator(seed: seed).fork(0x5150)
  }

  static func run(
    seed: UInt64, mutant: CollectionTimelineMutant? = nil, until expected: SimulationViolation.Kind? = nil
  ) -> SimulationResult {
    let run = ScenarioSimulation(seed: seed, mutant: mutant)
    return run.run(until: expected)
  }

  private func run(until expected: SimulationViolation.Kind?) -> SimulationResult {
    var violations: [SimulationViolation] = []
    var deviations: [String: Double] = [:]
    var frames = 0
    jump(to: TimelineAnchor(rowID: sim.store.rows[scenario.startRowIndex].id, offset: 0), settle: 30)
    for step in scenario.steps {
      perform(step)
      if let expected, sim.violations.contains(where: { $0.kind == expected }) {
        sim.tearDown()
        return SimulationResult(
          seed: seed, mutant: mutant?.rawValue ?? "none", violations: sim.violations, maxDeviation: sim.maxDeviation,
          exercise: exercise, frames: sim.frame)
      }
    }
    let saved = checkpoint()
    violations += sim.violations
    deviations.merge(sim.maxDeviation) { max($0, $1) }
    frames += sim.frame
    sim.tearDown()
    if let saved {
      let restore = relaunch(saved)
      violations += restore.violations
      deviations.merge(restore.maxDeviation) { max($0, $1) }
      frames += restore.frame
      restore.tearDown()
    }
    return SimulationResult(
      seed: seed, mutant: mutant?.rawValue ?? "none", violations: violations, maxDeviation: deviations,
      exercise: exercise, frames: frames)
  }

  // MARK: Frames

  /// One frame of a measured phase, tallying where its height changes applied relative to the anchor.
  func frame(scroll: CGFloat = 0, before: () -> Void = {}) {
    let topIndex = sim.topAnchor().flatMap { sim.store.index(of: $0.frame.rowID) }
    sim.step(scroll: scroll, before: before)
    guard let topIndex else { return }
    for batch in sim.frameBatches {
      for id in batch.heightChanges.keys {
        guard let index = sim.store.index(of: id) else { continue }
        if index < topIndex { exercise.growthAbove += 1 } else { exercise.growthBelow += 1 }
      }
    }
  }

  /// Runs `count` frames; `actions[i]` runs at the start of frame `i`.
  func frames(_ count: Int, actions: [Int: [() -> Void]] = [:]) {
    for index in 0..<count {
      frame { run(actions, at: index) }
    }
  }

  /// Runs the actions scheduled for frame `index`.
  func run(_ actions: [Int: [() -> Void]], at index: Int) {
    for action in actions[index] ?? [] { action() }
  }

  static func frameIndex(_ offset: Double) -> Int {
    Int((offset / ContainerSimulation.frameDuration).rounded())
  }

  func makeRequest() -> Int {
    nextRequest += 1
    return nextRequest
  }

  /// Device-pixel steps of a motion: frame `i` moves by `aligned(sum[0...i]) - aligned(sum[0..<i])`.
  func aligned(_ deltas: [Double]) -> [CGFloat] {
    let scale = Double(sim.window.screen.scale)
    var total = 0.0
    return deltas.map { delta in
      let before = (total * scale).rounded() / scale
      total += delta
      return CGFloat((total * scale).rounded() / scale - before)
    }
  }

  // MARK: Targets

  /// A row relative to the current top anchor, chosen from the laid-out geometry like the harness does.
  func target(_ target: RelativeRowTarget) -> TimelineRowID? {
    guard let top = sim.topAnchor(), let topIndex = sim.store.index(of: top.frame.rowID) else { return nil }
    if case .visibleBelowTopAnchor(let rank) = target {
      let viewport = sim.viewport
      let candidates = sim.rowFrames()
        .filter { $0.minY >= Double(viewport.minY) && $0.minY < Double(viewport.maxY) - 1 }
        .compactMap { frame in sim.store.index(of: frame.rowID).map { (index: $0, id: frame.rowID) } }
        .filter { $0.index > topIndex }
        .sorted { $0.index < $1.index }
      // A row taller than the rest of the viewport hides every row below it: the anchored row itself is then
      // the visible row (the harness would skip the growth; the simulation keeps it inside the viewport).
      guard !candidates.isEmpty else { return top.frame.rowID }
      return candidates[rank % candidates.count].id
    }
    return target.resolve(topAnchorIndex: topIndex, rowCount: sim.store.rows.count).map { sim.store.rows[$0].id }
  }

  /// The `rows`-th row below the last row whose top is inside the viewport.
  func belowViewport(rows: Int) -> TimelineRowID? {
    let viewport = sim.viewport
    guard
      let last = sim.rowFrames().filter({ $0.minY < Double(viewport.maxY) }).compactMap({
        sim.store.index(of: $0.rowID)
      }).max(),
      last + rows < sim.store.rows.count
    else { return nil }
    return sim.store.rows[last + rows].id
  }

  func enqueueGrowth(_ id: TimelineRowID?, points: Double, label: String) {
    guard let id else {
      sim.record(.workloadMissing, "no row for a scripted growth \(label)")
      return
    }
    sim.store.enqueue(.growth(id, points: points), request: makeRequest())
  }

  // MARK: Setup

  /// Unmeasured jump: places `anchor` through the controller's restore path, then lets the list settle.
  func jump(to anchor: TimelineAnchor, settle: Int) {
    sim.beginSetup("jump to \(anchor.rowID.rawValue)")
    sim.store.requestRestore(anchor, holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(settle)
  }

  // MARK: Restore

  /// Saves the reading position as the app does at a relaunch checkpoint; returns the saved anchor and the
  /// probe's top anchor at that moment (what the restore is judged against).
  private func checkpoint() -> (persisted: TimelineAnchor, checkpoint: TimelineAnchor)? {
    sim.beginSetup("checkpoint")
    guard let top = sim.topAnchor() else {
      sim.record(.restoreMissed, "no anchor to checkpoint")
      return nil
    }
    let defaults = UserDefaults(suiteName: "ContainerSimulation") ?? .standard
    sim.store.persistReadingAnchor(to: defaults)
    let persisted = sim.store.loadPersistedAnchor(from: defaults)
    defaults.removePersistentDomain(forName: "ContainerSimulation")
    guard let persisted else {
      sim.record(.restoreMissed, "no reading anchor persisted")
      return nil
    }
    return (persisted, TimelineAnchor(rowID: top.frame.rowID, offset: CGFloat(top.offset)))
  }

  /// A fresh store with the same structure and a fresh controller given the persisted anchor before its
  /// first layout. The first laid-out frame must show the checkpoint's row at its offset (within 1.0 pt),
  /// and the row then stays put while the restored list idles.
  private func relaunch(_ saved: (persisted: TimelineAnchor, checkpoint: TimelineAnchor)) -> ContainerSimulation {
    let structure = structure
    let restored = ContainerSimulation(timeline: timeline, mutant: mutant, restoring: saved.persisted) { store in
      for mutation in structure {
        if case .loadGap(_, let count) = mutation, let gapID = store.gapID {
          store.enqueue(.loadGap(gapID, count: count))
        } else {
          store.enqueue(mutation)
        }
      }
      // Twice: a replayed late change whose row the replayed structure creates waits for that batch.
      store.tick(now: ContainerSimulation.startTime)
      store.tick(now: ContainerSimulation.startTime)
      store.acknowledgeNewPosts()
    }
    restored.begin("relaunchRestore", moving: false)
    if let row = restored.visibleRows().first(where: { $0.rowID == saved.checkpoint.rowID }) {
      let error = row.minY - Double(restored.viewport.minY) - Double(saved.checkpoint.offset)
      exercise.restoreError = error
      if abs(error) > Double(ContainerSimulation.threshold) {
        restored.record(.restoreMissed, "\(row.rowID.rawValue) off by \(ContainerSimulation.format(error)) pt")
      }
    } else {
      restored.record(.restoreMissed, "\(saved.checkpoint.rowID.rawValue) not on screen after the restore")
    }
    restored.idle(60)
    return restored
  }
}
