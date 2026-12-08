import SwiftUI
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The last resolves step's late exercise (rule R11, `ScenarioStep.lateExercise`): each change is resolved
/// against the top anchor when it fires, like the harness does. One far off screen must apply in the frame it
/// arrives (the container judges every applied late change against the geometry before its batch,
/// `lateChangeOnScreen`); one on screen must still wait when the phase ends.
extension ScenarioSimulation {
  /// The late changes at their frames; each fired change is noted in `late`.
  func lateChanges(_ changes: [LateChange], into late: LateExerciseRun) -> [Int: [() -> Void]] {
    var actions: [Int: [() -> Void]] = [:]
    for change in changes {
      actions[ScenarioSimulation.frameIndex(change.offset), default: []].append { [self] in
        guard let mutation = lateMutation(change) else {
          sim.record(.workloadMissing, "no row for a late change \(change.kind) at \(change.target)")
          return
        }
        let request = makeRequest()
        sim.store.enqueue(mutation, request: request)
        late.fired.append(FiredLateChange(change: change, mutation: mutation, request: request, frame: sim.frame))
      }
    }
    return actions
  }

  /// At the end of the phase: every off-screen change applied in the frame it arrived, without waiting, and
  /// every on-screen one still waits. The applied ones join the structure the relaunch replays.
  func checkLate(_ late: LateExerciseRun) {
    for fired in late.fired {
      let (change, mutation, request, frame) = (fired.change, fired.mutation, fired.request, fired.frame)
      let entry = sim.store.lateLog.entry(request)
      if change.isOnScreen {
        if entry?.endedAt != nil || entry?.waitedOnScreen != true {
          sim.record(
            .lateChangeMisjudged,
            "on-screen \(mutation) (request \(request)) did not wait: \(String(describing: entry))")
        } else {
          exercise.lateWaiting += 1
        }
        continue
      }
      let applied = entry?.endedAt != nil
      let batchFrame = late.appliedFrames[request]
      if !applied || entry?.reason != .offScreen || entry?.waitedOnScreen == true || batchFrame != frame {
        sim.record(
          .lateChangeMisjudged,
          "off-screen \(mutation) (request \(request)) queued in frame \(frame) did not apply at once: "
            + "\(String(describing: entry)), applied in frame \(batchFrame.map(String.init) ?? "none")")
        continue
      }
      exercise.lateApplied += 1
      structure.append(mutation)
    }
  }

  /// The mutation of a late change: an insert below its row, a removal of its row. An on-screen insert's
  /// position (its row's bottom) must be inside the viewport: the row of the drawn rank, else the first visible
  /// row below the top anchor whose bottom is, else the top anchor (when the row below it is taller than the
  /// rest of the viewport).
  private func lateMutation(_ change: LateChange) -> TimelineMutation? {
    switch change.kind {
    case .removal:
      return target(change.target).map { .removeLate($0) }
    case .insert(let count):
      guard case .visibleBelowTopAnchor(let rank) = change.target else {
        return target(change.target).map { .insertLate(after: $0, count: count) }
      }
      let bottom = Double(sim.viewport.maxY) - 1
      let ranks = [rank] + (0..<rank)
      let rows =
        ranks.compactMap { target(.visibleBelowTopAnchor(rank: $0)) }
        + [sim.topAnchor()?.frame.rowID]
        .compactMap { $0 }
      let frames = sim.rowFrames()
      let row = rows.first { id in frames.contains { $0.rowID == id && $0.minY + $0.height < bottom } }
      return row.map { .insertLate(after: $0, count: count) }
    }
  }
}

/// The late changes a phase fired, and the frame whose batch applied each tagged one.
@MainActor
final class LateExerciseRun {
  var fired: [FiredLateChange] = []
  var appliedFrames: [Int: Int] = [:]
}

/// A late change the phase queued: its mutation, request and frame.
struct FiredLateChange {
  let change: LateChange
  let mutation: TimelineMutation
  let request: Int
  let frame: Int
}
