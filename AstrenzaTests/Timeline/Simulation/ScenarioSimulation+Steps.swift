import SwiftUI
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The scenario's steps, one simulated phase each.
extension ScenarioSimulation {
  func perform(_ step: ScenarioStep) {
    let name = "\(step.index) \(step.phase.rawValue)"
    let count = ScenarioSimulation.frameIndex(step.duration)
    switch step.action {
    case .hold:
      hold(step, name: name, frames: count)
    case .topInserts(let inserts):
      sim.begin(name, moving: false)
      frames(count, actions: topInserts(inserts))
    case .expand(let target):
      expand(target, name: name, frames: count)
    case .scriptedScroll(let deltas):
      scriptedScroll(deltas, step: step, name: name)
    case .drag(let distance, let duration):
      drag(distance: distance, duration: duration, step: step, name: name)
    case .fling(let distance):
      fling(distance: distance, step: step, name: name)
      touchFling(name: "\(step.index) flingEndedByTouch")
      scrollBack(name: "\(step.index) scrollBack")
    case .gapLoad(let count):
      gapLoad(count, name: name, frames: ScenarioSimulation.frameIndex(step.duration))
    case .dynamicType(let size):
      dynamicType(size.swiftUI, name: name, frames: count)
    case .muteAuthor(let target):
      mute(target, name: name, frames: count)
    case .relaunchCheckpoint:
      break
    }
  }

  /// A resting phase with its injected growth and its late exercise (`ScenarioSimulation+Late`).
  private func hold(_ step: ScenarioStep, name: String, frames count: Int) {
    sim.begin(name, moving: false)
    let late = LateExerciseRun()
    let actions = injections(step.injectedGrowth).merging(lateChanges(step.lateExercise, into: late)) { $0 + $1 }
    for index in 0..<count {
      frame { run(actions, at: index) }
      for request in sim.frameBatches.flatMap(\.requestIDs) { late.appliedFrames[request] = sim.frame }
    }
    checkLate(late)
  }

  /// Injected growth at its frame, resolved against the top anchor at that moment.
  func injections(_ growth: [GrowthInjection], from start: Int = 0) -> [Int: [() -> Void]] {
    var actions: [Int: [() -> Void]] = [:]
    for injection in growth {
      actions[start + ScenarioSimulation.frameIndex(injection.offset), default: []].append { [self] in
        enqueueGrowth(target(injection.target), points: injection.points, label: "\(injection.target)")
      }
    }
    return actions
  }

  private func topInserts(_ inserts: [TopInsert]) -> [Int: [() -> Void]] {
    var actions: [Int: [() -> Void]] = [:]
    for insert in inserts {
      actions[ScenarioSimulation.frameIndex(insert.offset), default: []].append { [self] in
        sim.store.enqueue(.insertAtTop(count: insert.count), request: makeRequest())
        structure.append(.insertAtTop(count: insert.count))
        exercise.topInsertedRows += insert.count
      }
    }
    return actions
  }

  // MARK: Expand

  /// Places an expandable row (long text or a content warning) below the top anchor, then expands it.
  private func expand(_ target: RelativeRowTarget, name: String, frames count: Int) {
    guard let id = expandable() else {
      sim.begin(name, moving: false)
      sim.record(.workloadMissing, "no expandable row below the anchor")
      return
    }
    sim.begin(name, moving: false)
    let before = sim.rowFrames().first { $0.rowID == id }?.height ?? 0
    frames(count, actions: [0: [{ [self] in sim.store.enqueue(.expand(id), request: makeRequest()) }]])
    let after = sim.rowFrames().first { $0.rowID == id }?.height ?? 0
    exercise.expandGrowth = after - before
  }

  /// The first expandable row visible below the top anchor. When none is, jumps (unmeasured) so the row
  /// above the next candidate is the top anchor, trying the following candidate when the row above it is too
  /// tall to show it (as the harness's expand setup does).
  private func expandable() -> TimelineRowID? {
    guard let top = sim.topAnchor(), let topIndex = sim.store.index(of: top.frame.rowID) else { return nil }
    if let visible = visibleExpandable(below: topIndex) { return visible }
    var candidate = nextExpandable(after: topIndex)
    for _ in 0..<3 {
      guard let next = candidate else { return nil }
      candidate = nextExpandable(after: next)
      jump(to: TimelineAnchor(rowID: sim.store.rows[next - 1].id, offset: 0), settle: 20)
      if let anchor = sim.topAnchor(), let index = sim.store.index(of: anchor.frame.rowID),
        let visible = visibleExpandable(below: index)
      {
        return visible
      }
    }
    return nil
  }

  private func visibleExpandable(below topIndex: Int) -> TimelineRowID? {
    guard let next = nextExpandable(after: topIndex) else { return nil }
    let viewport = sim.viewport
    let id = sim.store.rows[next].id
    guard let frame = sim.rowFrames().first(where: { $0.rowID == id }), frame.minY >= Double(viewport.minY),
      frame.minY < Double(viewport.maxY) - 1
    else { return nil }
    return id
  }

  private func nextExpandable(after index: Int) -> Int? {
    sim.store.rows.indices.dropFirst(index + 1).first { candidate in
      let row = sim.store.rows[candidate]
      return !row.state.isExpanded && sim.store.isExpandable(row.id)
    }
  }

  // MARK: Scrolling

  private func scriptedScroll(_ deltas: [Double], step: ScenarioStep, name: String) {
    sim.begin(name, moving: true)
    let scroller = ScriptedScroller(deltas: deltas, scale: Double(sim.window.screen.scale), store: sim.store)
    let actions = injections(step.injectedGrowth)
    var index = 0
    while (!scroller.isFinished || index < deltas.count) && index < deltas.count + 10 {
      frame {
        run(actions, at: index)
        scroller.step()
      }
      exercise.scripted += sim.frameBatches.reduce(0) { $0 + Double($1.scrollDelta) }
      index += 1
    }
    frames(10)
  }

  /// A finger drag: the content follows the finger every frame (positive distance = content moves down).
  private func drag(distance: Double, duration: Double, step: ScenarioStep, name: String) {
    sim.begin(name, moving: true)
    let count = ScenarioSimulation.frameIndex(duration)
    let motion = aligned(Array(repeating: -distance / Double(count), count: count))
    let actions = injections(step.injectedGrowth)
    sim.momentum.isTracking = true
    for (index, delta) in motion.enumerated() {
      frame(scroll: delta) { run(actions, at: index) }
      exercise.dragged += abs(Double(delta))
    }
    sim.momentum.isTracking = false
    frames(10)
  }

  /// The user drags back 2000 to 3000 pt over the rows the drag and the flings passed (content moves down).
  /// First a row the list laid out earlier grows while it is more than two viewport heights above the screen
  /// (1900 pt, up to 300 pt short of the return), so the drag back crosses rows that moved while off screen:
  /// their cells must be drawn at their new frames.
  private func scrollBack(name: String) {
    sim.begin(name, moving: true)
    let distance = generator.double(in: 2_000...3_000)
    let above = generator.double(in: 1_900...max(1_900, distance - 300))
    let points = Double(generator.int(in: ResolveScheduleBuilder.growthRange))
    let layout = sim.controller.layout
    let ruler = sim.controller.rulerY
    let index = layout.firstIndex(endingBelow: ruler - CGFloat(above))
    frame {
      enqueueGrowth(
        index < layout.count ? sim.controller.ids[index] : nil, points: points, label: "far above the viewport")
    }
    exercise.farGrowth += 1
    let count = 90
    let motion = aligned(Array(repeating: -distance / Double(count), count: count))
    sim.momentum.isTracking = true
    for delta in motion {
      frame(scroll: delta)
      exercise.dragged += abs(Double(delta))
    }
    sim.momentum.isTracking = false
    frames(10)
  }

  // MARK: Gap, Dynamic Type, mute

  private func gapLoad(_ count: Int, name: String, frames frameCount: Int) {
    guard let gapID = sim.store.gapID, let gapIndex = sim.store.index(of: gapID),
      gapIndex + 1 < sim.store.rows.count
    else {
      sim.begin(name, moving: false)
      sim.record(.workloadMissing, "no gap row")
      return
    }
    let survivor = sim.store.rows[gapIndex + 1].id
    jump(to: TimelineAnchor(rowID: survivor, offset: CGFloat(TimelineSpikeHarness.gapSurvivorOffset)), settle: 20)
    sim.begin(name, moving: false)
    frames(
      frameCount,
      actions: [
        0: [
          { [self] in
            sim.store.enqueue(.loadGap(gapID, count: count), request: makeRequest())
            structure.append(.loadGap(gapID, count: count))
          }
        ]
      ])
    exercise.gapRowsInserted = sim.store.gapID == nil ? count : 0
  }

  private func dynamicType(_ size: DynamicTypeSize, name: String, frames count: Int) {
    sim.begin(name, moving: false)
    let before = sim.rowFrames()
    frames(count, actions: [0: [{ [self] in sim.controller.update(dynamicTypeSize: size, activation: .none) }]])
    let after = Dictionary(sim.rowFrames().map { ($0.rowID, $0.height) }) { first, _ in first }
    if before.contains(where: { row in after[row.rowID].map { abs($0 - row.height) > 0.5 } ?? false }) {
      exercise.dynamicTypeChanges += 1
    }
  }

  private func mute(_ target: RelativeRowTarget, name: String, frames count: Int) {
    sim.begin(name, moving: false)
    guard let id = self.target(target), let author = sim.store.event(id)?.author.id else {
      sim.record(.workloadMissing, "no mute target")
      return
    }
    frames(
      count,
      actions: [0: [{ [self] in sim.store.enqueue(.muteAuthor(authorID: author), request: makeRequest()) }]])
    exercise.mutedRows =
      sim.store.rows.filter { sim.store.event($0.id)?.author.id == author && $0.state.isDimmedByMute }.count
  }
}
