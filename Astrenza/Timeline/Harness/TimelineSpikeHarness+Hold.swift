import QuartzCore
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

  /// Starts recording the store's hold events in the phase: the sample that presents each release, and the
  /// batch that applies it (`noteHoldBatch`, after the harness numbered the batch).
  func startHoldRecording(_ store: TimelineStore) -> HoldRecorder {
    let recorder = HoldRecorder(store: store)
    holdRecorder = recorder
    recorder.observer = store.addApplyObserver { [weak self] batch in
      guard let self else { return }
      self.noteHoldBatch(batch, sequence: self.batchSequence)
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
  /// that the phase is inconclusive (never a pass), with the usual interaction attempts.
  func holdExerciseActions(_ step: ScenarioStep, workload: PhaseWorkload, recorder: HoldRecorder) -> TimedActions {
    let store = recorder.store
    var actions = TimedActions()
    guard let exercise = step.holdExercise else { return actions }
    actions.gate = { [weak self] in self?.growthWindowOpen?() ?? true }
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

/// Fling: the momentum hold's events in one phase (plan 4.5 c), taken when the probe closed the phase. Items
/// are held changes of one row each (a growth resolve, a growth or expand mutation), so background resolves
/// count. The phase fails when an item was released while the list decelerated, was still held at the
/// phase's last sample, or a release was not presented in the phase, or when a wait before the closure timed
/// out (`SpikeHoldFailure`); `scripts/check_hold.py` re-derives the verdict from this record and the samples.
struct SpikeHoldEvidence: Codable, Sendable, Equatable {
  /// Items held during the phase (`items.count`).
  var held = 0
  /// Items released during the phase (the items of `releases`).
  var released = 0
  /// Of those, released while the list was decelerating with no finger on it.
  var releasedWhileDecelerating = 0
  /// Items still held when the probe closed the phase (`pending.count`).
  var pendingAtEnd = 0
  /// Per release: the sample that presented it (-1 when none did) and why the list released it
  /// (`GrowthHoldRelease`: stopped, touch; perFrame only for the mutant, detached when the list went away).
  var releaseSamples: [Int] = []
  var releaseReasons: [String] = []
  /// Every item held in the phase.
  var items: [SpikeHeldItem] = []
  /// Every release in the phase, in order.
  var releases: [SpikeHoldRelease] = []
  /// Numbers of the items still held at the closure.
  var pending: [Int] = []
  /// The phase's hold exercise and the release (index into `releases`) that applied it.
  var exercise: SpikeHoldExercise?
  var waits = HoldWaits()

  init(items: [SpikeHeldItem], releases: [SpikeHoldRelease], pending: [Int], waits: HoldWaits) {
    self.items = items
    self.releases = releases
    self.pending = pending
    self.waits = waits
    held = items.count
    released = releases.reduce(0) { $0 + $1.items.count }
    releasedWhileDecelerating = releases.filter { $0.decelerating && !$0.tracking }.reduce(0) { $0 + $1.items.count }
    pendingAtEnd = pending.count
    releaseSamples = releases.map { $0.sample ?? -1 }
    releaseReasons = releases.map(\.reason)
  }

  /// The phase's failures on this evidence.
  func failures(label: String) -> [String] {
    var failures: [String] = []
    if !waits.listStopped {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdListNotStopped.rawValue)(the list still decelerated "
          + "\(TimelineSpikeHarness.holdStopTimeout) s after the fling's motion ended)")
    }
    if releasedWhileDecelerating > 0 {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleasedWhileDecelerating.rawValue)(items: \(releasedWhileDecelerating), "
          + "releases at samples \(releaseSamples) \(releaseReasons))")
    }
    if pendingAtEnd > 0 || !waits.drained {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdNotDrained.rawValue)(pending: \(pendingAtEnd), list stopped: "
          + "\(waits.listStopped))")
    }
    let unpresented = releases.filter { $0.sample == nil || $0.batch == nil }
    if !unpresented.isEmpty {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleaseNotPresented.rawValue)(\(unpresented.count) of \(releases.count) "
          + "releases without a presenting sample or batch)")
    }
    if !waits.releaseSettled {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleaseNotSettled.rawValue)(the release's commits were not sampled "
          + "within \(TimelineSpikeHarness.holdSettleTimeout) s)")
    }
    return failures
  }
}

/// One held change.
struct SpikeHeldItem: Codable, Sendable, Equatable {
  /// Number of the item in the store's hold log (`GrowthHoldLog.Item.item`).
  let item: Int
  let row: String
  /// resolve, growth or expand.
  let kind: String
  /// Announced growth in points (`nil` for expand).
  let points: Double?
  let request: Int?

  init(_ item: GrowthHoldLog.Item) {
    self.item = item.item
    row = item.rowID.rawValue
    kind = item.kind.rawValue
    points = item.points
    request = item.request
  }
}

/// One release: why, the list's scroll state at that moment, the items it applied, the batch that applied
/// them and the sample that presented it.
struct SpikeHoldRelease: Codable, Sendable, Equatable {
  /// The sample that presents the release (`frame`: the UI update the batch was applied in).
  struct Presentation: Codable, Sendable, Equatable {
    let sample: Int
    let frame: Int
  }

  /// The applied batch: its sequence number in the seed (`SpikeAppliedMutation.batch`), the rows whose layout
  /// it changed, and its tagged requests.
  struct Batch: Codable, Sendable, Equatable {
    let sequence: Int
    let rows: [String]
    let requests: [Int]
  }

  let reason: String
  /// Captured when the list released the items.
  let decelerating: Bool
  let tracking: Bool
  let items: [Int]
  /// Rows of the released items, in item order.
  let rows: [String]
  let requests: [Int]
  let sample: Int?
  let frame: Int?
  let batch: Batch?

  init(_ release: GrowthHoldLog.Release, presentation: Presentation?, batch: Batch?) {
    reason = release.reason.rawValue
    decelerating = release.state.decelerating
    tracking = release.state.tracking
    items = release.items
    rows = release.rowIDs.map(\.rawValue)
    requests = release.requests
    sample = presentation?.sample
    frame = presentation?.frame
    self.batch = batch
  }
}

/// The phase's hold exercise: the tagged growth, the item the list held for it, and the release that applied it.
struct SpikeHoldExercise: Codable, Sendable, Equatable {
  let request: Int
  let row: String
  let points: Double
  let item: Int?
  /// Index into `SpikeHoldEvidence.releases`.
  let release: Int?
}

/// Why a fling phase failed on its hold evidence.
enum SpikeHoldFailure: String, Sendable {
  /// Held growth was applied while the list still decelerated (the hold did not last the momentum).
  case holdReleasedWhileDecelerating
  /// Held growth was still pending when the phase closed, 2 s after the list stopped.
  case holdNotDrained
  /// The list did not stop decelerating within 5 s after the fling's motion ended.
  case holdListNotStopped
  /// A release was not presented by a sample of the phase or not applied by a recorded batch.
  case holdReleaseNotPresented
  /// The release's commits were not sampled within 1 s.
  case holdReleaseNotSettled
}
