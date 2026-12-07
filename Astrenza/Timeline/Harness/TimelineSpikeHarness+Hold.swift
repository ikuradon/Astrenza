import QuartzCore
import TimelineSpikeKit
import UIKit

/// Fling phases and the list's momentum hold (plan 4.5 c): the hold exercise, the bounded drain wait before
/// the phase closes, and the hold evidence with its verdict (`SpikeHoldEvidence`, `SpikeHoldFailure`).
extension TimelineSpikeHarness {
  /// Seconds to wait for the list to stop decelerating after the fling's motion ended.
  static let holdStopTimeout = 5.0
  /// Seconds after the list stopped within which held growth must have been applied (else `holdNotDrained`).
  static let holdDrainTimeout = 2.0

  /// Ends an interaction's phase; a fling first drains the momentum hold (`drainHold`).
  func finishInteractionPhase(
    _ step: ScenarioStep, seed: UInt64, startTime: Double, workload: PhaseWorkload, recorder: HoldRecorder?
  ) async -> SpikePhaseReport {
    var hold: SpikeHoldEvidence?
    if let recorder {
      hold = await drainHold(recorder.store, recorder: recorder, workload: workload, seed: seed, step: step)
    }
    var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: workload)
    phase.hold = hold
    return phase
  }

  /// Starts recording the store's hold releases presented in the phase.
  func startHoldRecording(_ store: TimelineStore) -> HoldRecorder {
    let recorder = HoldRecorder(store: store)
    store.onHoldRelease = { [weak self, recorder] release in
      guard let self, self.probe.isPhaseActive else { return }
      // The batch is presented by the next sample.
      recorder.releaseSamples.append(self.probe.activeSampleCount)
      recorder.releaseReasons.append(release.reason.rawValue)
      recorder.releasedRequests.formUnion(release.requests)
    }
    return recorder
  }

  /// The step's hold exercise (`ScenarioStep.holdExercise`): one growth of a visible row during the
  /// deceleration, gated like the fling's other injected growth. The phase requires that the list held it
  /// and released it within the phase, and that a sample presented it; without that the phase is
  /// inconclusive (never a pass), with the usual interaction attempts.
  func holdExerciseActions(_ step: ScenarioStep, workload: PhaseWorkload, recorder: HoldRecorder) -> TimedActions {
    let store = recorder.store
    var actions = TimedActions()
    guard let exercise = step.holdExercise else { return actions }
    actions.gate = { [weak self] in self?.growthWindowOpen?() ?? true }
    workload.require("hold exercise: growth of a visible row held during the deceleration and released in the phase") {
      [recorder] record in
      guard let request = recorder.exerciseRequest, let row = recorder.exerciseRow else { return false }
      let applied = workload.applied.contains { batch in
        batch.requests.contains(request)
          && (batch.heightChanges[row.rawValue].flatMap { $0 } ?? 0) >= exercise.points - 1e-9
      }
      return store.holdLog.heldRequests.contains(request) && recorder.releasedRequests.contains(request) && applied
        && Self.presented(request, in: record)
    }
    actions.add(at: exercise.offset, gated: true) { [weak self] in
      guard let self else { return }
      guard let id = self.resolve(exercise.target, in: store) else {
        workload.inconclusive.append("hold exercise: no visible row below the top anchor")
        return
      }
      let request = self.makeRequestID()
      store.enqueue(.growth(id, points: exercise.points), request: request)
      (recorder.exerciseRequest, recorder.exerciseRow) = (request, id)
      workload.request(
        SpikeRequestedMutation(
          step: step.index, offset: exercise.offset, kind: "holdExercise", rowID: id.rawValue,
          points: exercise.points, request: request))
    }
    return actions
  }

  /// After the fling's motion ended: waits (bounded) for the list to stop decelerating and for its held
  /// growth to apply, then for the release batch's commits, so the release frame is a judged sample of the
  /// phase. Returns the phase's hold evidence and adds its failures to the workload.
  func drainHold(
    _ store: TimelineStore, recorder: HoldRecorder, workload: PhaseWorkload, seed: UInt64, step: ScenarioStep
  ) async -> SpikeHoldEvidence {
    let stopped = await wait(timeout: Self.holdStopTimeout) { [weak self] in self?.listIsAtRest() ?? true }
    let drained =
      stopped
      ? await wait(timeout: Self.holdDrainTimeout) { store.heldGrowthCount == 0 } : store.heldGrowthCount == 0
    if drained && !recorder.releaseSamples.isEmpty {
      _ = await wait(timeout: 1) { [probe] in (probe.commitsSinceLayoutChange ?? .max) > Self.quietCommits }
    }
    let log = store.holdLog
    let evidence = SpikeHoldEvidence(
      held: log.held - recorder.start.held, released: log.released - recorder.start.released,
      releasedWhileDecelerating: log.releasedWhileDecelerating - recorder.start.releasedWhileDecelerating,
      pendingAtEnd: store.heldGrowthCount, releaseSamples: recorder.releaseSamples,
      releaseReasons: recorder.releaseReasons)
    let label = "seed \(seed) step \(step.index) [\(step.phase.rawValue)] hold"
    if evidence.releasedWhileDecelerating > 0 {
      workload.failures.append(
        "\(label): \(SpikeHoldFailure.holdReleasedWhileDecelerating.rawValue)(items: "
          + "\(evidence.releasedWhileDecelerating), releases at samples \(evidence.releaseSamples) "
          + "\(evidence.releaseReasons))")
    }
    if evidence.pendingAtEnd > 0 {
      workload.failures.append(
        "\(label): \(SpikeHoldFailure.holdNotDrained.rawValue)(pending: \(evidence.pendingAtEnd), list stopped: "
          + "\(stopped))")
    }
    return evidence
  }
}

/// The hold releases of one fling phase, and its hold exercise.
@MainActor
final class HoldRecorder {
  let store: TimelineStore
  /// The store's hold log when the phase (attempt) started.
  let start: GrowthHoldLog
  var releaseSamples: [Int] = []
  var releaseReasons: [String] = []
  /// Tagged requests among the growth released while the phase was measured.
  var releasedRequests: Set<Int> = []
  var exerciseRequest: Int?
  var exerciseRow: TimelineRowID?

  init(store: TimelineStore) {
    self.store = store
    self.start = store.holdLog
  }
}

/// Fling: the momentum hold's events in one phase (plan 4.5 c). Counts are hold events per growth item (a
/// scheduled resolve or a growth mutation of one row), not request ids, so background resolves count.
/// The phase fails when held growth was released while the list decelerated or was still pending at the
/// phase's last sample (`SpikeHoldFailure`); `scripts/check_hold.py` re-derives that from this record.
struct SpikeHoldEvidence: Codable, Sendable, Equatable {
  /// Growth items the list held during the phase.
  var held = 0
  /// Held growth items applied during the phase.
  var released = 0
  /// Of those, applied while the list was decelerating with no finger on it.
  var releasedWhileDecelerating = 0
  /// Held growth items still pending at the phase's last sample.
  var pendingAtEnd = 0
  /// Per release (one batch each): the sample that presented it, and why the list released it
  /// (`GrowthHoldRelease`: stopped, touch; perFrame only for the mutant).
  var releaseSamples: [Int] = []
  var releaseReasons: [String] = []
}

/// Why a fling phase failed on its hold evidence.
enum SpikeHoldFailure: String, Sendable {
  /// Held growth was applied while the list still decelerated (the hold did not last the momentum).
  case holdReleasedWhileDecelerating
  /// Held growth was still pending when the phase closed, 2 s after the list stopped.
  case holdNotDrained
}
