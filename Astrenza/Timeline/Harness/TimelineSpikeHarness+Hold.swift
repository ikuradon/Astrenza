import QuartzCore
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Fling phases and the list's momentum hold (plan 4.5 c): the hold exercise, the bounded waits before the
/// phase closes, and the hold evidence with its verdict (`SpikeHoldEvidence`, `SpikeHoldFailure`).
extension TimelineSpikeHarness {
  /// Seconds to wait for the list to stop decelerating after the fling's motion ended (else `holdListNotStopped`).
  nonisolated static let holdStopTimeout = 5.0
  /// Seconds after the list stopped within which held growth must have been applied (else `holdNotDrained`).
  nonisolated static let holdDrainTimeout = 2.0
  /// Seconds after the release within which its commits must have been sampled (else `holdReleaseNotSettled`).
  nonisolated static let holdSettleTimeout = 1.0

  /// Ends an interaction's phase. A fling first waits for the momentum hold to drain (`drainHold`); its hold
  /// evidence is taken when the probe closes the phase (`AnchorProbe.onPhaseClosed`), so the items still
  /// pending and the releases are those of the phase's last sample.
  func finishInteractionPhase(
    _ step: ScenarioStep, seed: UInt64, startTime: Double, workload: PhaseWorkload, recorder: HoldRecorder?
  ) async -> SpikePhaseReport {
    guard let recorder else { return await finishPhase(step, seed: seed, startTime: startTime, workload: workload) }
    let waits = await drainHold(recorder)
    let label = "seed \(seed) step \(step.index) [\(step.phase.rawValue)] hold"
    probe.onPhaseClosed = { [recorder] in recorder.close(waits: waits, workload: workload, label: label) }
    var phase = await finishPhase(step, seed: seed, startTime: startTime, workload: workload)
    probe.onPhaseClosed = nil
    phase.hold = recorder.evidence
    return phase
  }

  /// The list coasts (the store's growth hold's scroll state), as every logged batch records it.
  var isCoasting: Bool { store?.growthHold?.isDecelerating == true }

  /// Starts recording the store's hold events in the phase: the sample that presents each release, and the
  /// batch that applies it (`noteHoldBatch`, after the harness numbered the batch).
  func startHoldRecording(_ store: TimelineStore) -> HoldRecorder {
    let recorder = HoldRecorder(store: store)
    holdRecorder = recorder
    recorder.observer = store.addApplyObserver { [weak self, recorder] batch in
      guard let self else { return }
      self.noteHoldBatch(batch, sequence: self.batchSequence)
      // Rows inserted or removed while the list decelerates: the hold did not hold a top insert or gap load.
      if !recorder.isClosed, !batch.insertedIDs.isEmpty || !batch.removedIDs.isEmpty,
        store.growthHold?.isDecelerating == true
      {
        recorder.structureWhileDecelerating.append(self.batchSequence)
      }
    }
    store.onHoldRelease = { [weak self, recorder] release in
      guard let self, self.probe.isPhaseActive, !recorder.isClosed else { return }
      // The batch is presented by the next sample.
      recorder.presentations[release.time] = SpikeHoldRelease.Presentation(
        sample: self.probe.activeSampleCount, frame: self.probe.updateIndex + 1)
    }
    return recorder
  }

  /// Stops recording (the interaction ended).
  func stopHoldRecording(_ store: TimelineStore) {
    store.onHoldRelease = nil
    if let observer = holdRecorder?.observer { store.removeApplyObserver(observer) }
    holdRecorder = nil
  }

  /// The batch built in a release's tick (same `time`) is the one that applies the released items. The harness
  /// logged it (`SpikeAppliedMutation`) as batch `sequence`: a release batch always changes layout.
  func noteHoldBatch(_ batch: TimelineApplyBatch, sequence: Int) {
    guard let recorder = holdRecorder, !recorder.isClosed, recorder.presentations[batch.time] != nil,
      batch.changesLayout
    else { return }
    recorder.batches[batch.time] = SpikeHoldRelease.Batch(
      sequence: sequence, rows: batch.layoutChangedRows.map(\.rawValue), requests: batch.requestIDs)
  }

  /// The step's hold exercise (`ScenarioStep.holdExercise`): one growth of a visible row during the
  /// deceleration, gated like the fling's other injected growth. The phase requires that the list held it,
  /// that one release in the phase applied it in a presented batch, and that a sample presented it; without
  /// that the phase is inconclusive (never a pass), with the usual interaction attempts. The step's insert
  /// exercise (`insertExercise`) is added the same way (`insertExerciseAction`).
  func holdExerciseActions(_ step: ScenarioStep, workload: PhaseWorkload, recorder: HoldRecorder) -> TimedActions {
    let store = recorder.store
    var actions = TimedActions()
    actions.gate = { [weak self] in self?.growthWindowOpen?() ?? true }
    if let insert = step.insertExercise { insertExerciseAction(insert, step, workload, recorder, into: &actions) }
    guard let exercise = step.holdExercise else { return actions }
    workload.require("hold exercise: growth of a visible row held during the deceleration and released in the phase") {
      [recorder] record in
      guard let request = recorder.exerciseRequest, let row = recorder.exerciseRow,
        let release = recorder.evidence?.exercise?.release,
        let batch = recorder.evidence?.releases[release].batch
      else { return false }
      let applied = workload.applied.contains { entry in
        entry.batch == batch.sequence && entry.requests.contains(request)
          && (entry.heightChanges[row.rawValue].flatMap { $0 } ?? 0) >= exercise.points - 1e-9
      }
      return applied && Self.presented(request, in: record)
    }
    actions.add(at: exercise.offset, gated: true) { [weak self] in
      guard let self else { return }
      guard let id = self.resolve(exercise.target, in: store) else {
        workload.inconclusive.append("hold exercise: no visible row below the top anchor")
        return
      }
      let request = self.makeRequestID()
      store.enqueue(.growth(id, points: exercise.points), request: request)
      (recorder.exerciseRequest, recorder.exerciseRow, recorder.exercisePoints) = (request, id, exercise.points)
      workload.request(
        SpikeRequestedMutation(
          step: step.index, offset: exercise.offset, kind: "holdExercise", rowID: id.rawValue,
          points: exercise.points, request: request))
    }
    return actions
  }

  /// The insert exercise: a top insert during the deceleration, enqueued when the fling's growth gate is open.
  /// The phase requires that the list held it and that one release in the phase applied it (its rows inserted
  /// in a presented batch); without that the phase is inconclusive. A top insert applied while the list
  /// decelerated fails the phase (`holdStructureWhileDecelerating`).
  private func insertExerciseAction(
    _ insert: TopInsert, _ step: ScenarioStep, _ workload: PhaseWorkload, _ recorder: HoldRecorder,
    into actions: inout TimedActions
  ) {
    let store = recorder.store
    workload.require(
      "insert exercise: top insert held during the deceleration and released in the phase"
    ) { [recorder] record in
      guard let request = recorder.insertRequest, let release = recorder.evidence?.insertExercise?.release,
        let batch = recorder.evidence?.releases[release].batch
      else { return false }
      let applied = workload.applied.contains { entry in
        entry.batch == batch.sequence && entry.requests.contains(request) && entry.inserted.count >= insert.count
      }
      return applied && Self.presented(request, in: record)
    }
    actions.add(at: insert.offset, gated: true) { [weak self] in
      guard let self else { return }
      let request = self.makeRequestID()
      store.enqueue(.insertAtTop(count: insert.count), request: request)
      self.mutationLog.append(SpikeMutationRecord(kind: .insertAtTop, count: insert.count))
      (recorder.insertRequest, recorder.insertCount) = (request, insert.count)
      workload.request(
        SpikeRequestedMutation(
          step: step.index, offset: insert.offset, kind: "insertExercise", rowID: nil, points: Double(insert.count),
          request: request))
    }
  }

  /// After the fling's motion ended: waits (bounded) for the list to stop decelerating, for its held growth to
  /// apply, and then for the release's commits, so the release frame and the frames after it are judged
  /// samples of the phase. A wait that times out fails the phase (`HoldRecorder.close`).
  func drainHold(_ recorder: HoldRecorder) async -> HoldWaits {
    let store = recorder.store
    var waits = HoldWaits()
    waits.listStopped = await wait(timeout: Self.holdStopTimeout) { [weak self] in self?.listIsAtRest() ?? true }
    waits.drained =
      waits.listStopped
      ? await wait(timeout: Self.holdDrainTimeout) { store.heldGrowthCount == 0 } : store.heldGrowthCount == 0
    if waits.drained && !recorder.presentations.isEmpty {
      waits.releaseSettled = await wait(timeout: Self.holdSettleTimeout) { [probe] in
        (probe.commitsSinceLayoutChange ?? .max) > Self.quietCommits
      }
    }
    return waits
  }
}

/// Outcomes of the waits before a fling phase closes.
struct HoldWaits: Codable, Sendable, Equatable {
  /// The list stopped decelerating within `holdStopTimeout`.
  var listStopped = false
  /// Nothing was held any more within `holdDrainTimeout` after that.
  var drained = false
  /// The release's commits were sampled within `holdSettleTimeout` (true when nothing was released).
  var releaseSettled = true
}

/// The hold events of one fling phase (attempt), and its hold exercise. Closed by the probe when it closes the
/// phase: the evidence is the store's hold log and held items at that moment.
@MainActor
final class HoldRecorder {
  let store: TimelineStore
  /// The store's hold log when the phase (attempt) started.
  let start: GrowthHoldLog
  /// Per release (by its store tick): the sample that presents it, and the batch that applies it.
  var presentations: [Double: SpikeHoldRelease.Presentation] = [:]
  var batches: [Double: SpikeHoldRelease.Batch] = [:]
  var exerciseRequest: Int?
  var exerciseRow: TimelineRowID?
  var exercisePoints: Double?
  /// The insert exercise's tagged top insert.
  var insertRequest: Int?
  var insertCount: Int?
  /// Sequences of batches that inserted or removed rows while the list decelerated.
  var structureWhileDecelerating: [Int] = []
  /// The store apply observer that notes release batches.
  var observer: Int?
  private(set) var evidence: SpikeHoldEvidence?
  var isClosed: Bool { evidence != nil }

  init(store: TimelineStore) {
    self.store = store
    self.start = store.holdLog
  }

  /// Takes the evidence at the probe's phase closure and adds the phase's hold failures to `workload`.
  func close(waits: HoldWaits, workload: PhaseWorkload, label: String) {
    guard evidence == nil else { return }
    let log = store.holdLog
    let items = log.items.dropFirst(start.items.count).map(SpikeHeldItem.init)
    let releases = log.releases.dropFirst(start.releases.count).map { release in
      SpikeHoldRelease(release, presentation: presentations[release.time], batch: batches[release.time])
    }
    var evidence = SpikeHoldEvidence(items: items, releases: releases, pending: store.heldItems, waits: waits)
    evidence.structureWhileDecelerating = structureWhileDecelerating
    if let request = insertRequest, let count = insertCount {
      let item = items.first { $0.request == request }?.item
      evidence.insertExercise = SpikeInsertExercise(
        request: request, count: count, item: item,
        release: item.flatMap { item in releases.firstIndex { $0.items.contains(item) } })
    }
    if let request = exerciseRequest, let row = exerciseRow, let points = exercisePoints {
      let item = items.first { $0.request == request }?.item
      evidence.exercise = SpikeHoldExercise(
        request: request, row: row.rawValue, points: points, item: item,
        release: item.flatMap { item in releases.firstIndex { $0.items.contains(item) } })
    }
    self.evidence = evidence
    workload.failures += evidence.failures(label: label)
  }
}
