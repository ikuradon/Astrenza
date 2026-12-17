import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// Scenario steps: timed phases and scripted scroll (real interactions: `+Interactions`; faults: `+Faults`).
extension TimelineSpikeHarness {
  /// Gap setup: the surviving post right below the gap is placed this far below the ruler.
  static let gapSurvivorOffset = 20.0
  /// Commits after a batch before a timed phase starts (a batch's mutation window spans 4 commits).
  static let quietCommits = 4
  /// Samples ahead within which an expected handoff closes the growth gate (the window plus margin).
  static let handoffClearance = 6

  // MARK: Steps

  func runStep(_ step: ScenarioStep, store: TimelineStore, seed: UInt64) async -> SpikePhaseReport {
    switch step.action {
    case .relaunchCheckpoint:
      return checkpoint(step, store: store, seed: seed)
    case .drag(let distance, let duration):
      let request = interactionRequest(kind: .drag, distance: distance, duration: duration)
      return await runInteractionStep(step, store: store, seed: seed, request: request)
    case .fling(let distance):
      let request = interactionRequest(kind: .fling, distance: distance, duration: 0.15)
      return await runInteractionStep(step, store: store, seed: seed, request: request)
    case .gapLoad:
      switch await prepareGap(store) {
      case .failure(let problem): return inconclusivePhase(step, reason: problem.message)
      case .success(let survivor): return await runTimedPhase(step, store: store, seed: seed, pinned: survivor)
      }
    case .expand:
      switch await prepareExpand(store) {
      case .failure(let problem): return inconclusivePhase(step, reason: problem.message)
      case .success(let target): return await runTimedPhase(step, store: store, seed: seed, expandTarget: target)
      }
    default:
      return await runTimedPhase(step, store: store, seed: seed)
    }
  }

  // MARK: Timed phases

  /// Static phases and scripted scroll: measured for `step.duration` from the first sample.
  func runTimedPhase(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, pinned: TimelineRowID? = nil,
    expandTarget: TimelineRowID? = nil
  ) async -> SpikePhaseReport {
    guard let viewport, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
    var scroller: ScriptedScroller?
    if case .scriptedScroll(let deltas) = step.action {
      scroller = ScriptedScroller(deltas: deltas, scale: Double(window.screen.scale), store: store)
    }
    // Start away from earlier batches, so their mutation windows rarely reach into the phase.
    _ = await wait(timeout: 1) { [probe] in (probe.commitsSinceLayoutChange ?? .max) > Self.quietCommits }
    probe.beginPhase(
      ProbePhaseSpec(
        stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: step.checksSecondaryAnchor,
        viewport: viewport, pinnedTopID: pinned))
    let workload = PhaseWorkload(step: step.index)
    currentWorkload = workload
    defer { currentWorkload = nil }
    guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
      return await finishPhase(step, seed: seed, startTime: now, workload: workload)
    }
    let startTime = now
    growthPlacement = step.growthPlacement
    var actions = timedActions(step, store: store, workload: workload)
    if let target = expandTarget {
      actions.add(at: 0, expansion(of: target, step: step, store: store, workload: workload))
    }
    if let fault = configuration.fault, fault.phase == .idle, step.index == 0, step.phase == .idle {
      actions.add(at: step.duration / 2) { [weak self] in self?.injectFault(fault) }
    }
    probe.hitch.active = scroller != nil
    if scroller != nil {
      // Scripted scroll: no height change where its window would meet a handoff.
      growthWindowOpen = { [probe] in !probe.handoffExpected(withinSamples: Self.handoffClearance) }
    }
    defer { growthWindowOpen = nil }
    stepTick = { now in
      actions.fire(elapsed: now - startTime)
      scroller?.step()
    }
    let minimum = max(step.duration, Double(scroller?.deltas.count ?? 0) / 60)
    _ = await wait(timeout: .infinity) { [weak self] in
      guard let self else { return true }
      return self.now - startTime >= minimum && (scroller?.isFinished ?? true)
    }
    _ = await wait(frames: 2)
    stepTick = nil
    probe.hitch.active = false
    growthPlacement = .none
    if !actions.isEmpty { workload.inconclusive.append("\(actions.pendingCount) timed actions did not fire") }
    if let scroller { checkScrollRequests(of: scroller, store: store, workload: workload) }
    return await finishPhase(step, seed: seed, startTime: startTime, workload: workload)
  }

  /// The setup-validated expansion of `target` at the phase start, required to grow the row.
  private func expansion(
    of target: TimelineRowID, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload
  ) -> () -> Void {
    { [weak self] in
      guard let self else { return }
      let request = self.makeRequestID()
      store.enqueue(.expand(target), request: request)
      workload.request(
        SpikeRequestedMutation(
          step: step.index, offset: 0, kind: "expand", rowID: target.rawValue, points: nil, request: request))
      workload.require("expand \(target.rawValue) (request \(request)) presented and grows the visible row") { record in
        Self.presented(request, in: record) && Self.heightGrowth(of: target, in: record) >= 1
      }
    }
  }

  /// Every scripted scroll request must have been applied by the implementation.
  private func checkScrollRequests(of scroller: ScriptedScroller, store: TimelineStore, workload: PhaseWorkload) {
    let missing = scroller.requestIDs.filter { !store.appliedScrollIDs.contains($0) }
    guard !missing.isEmpty else { return }
    workload.failures.append(
      "the implementation did not honour \(missing.count) of \(scroller.requestIDs.count) scroll requests")
  }

  // MARK: Finish

  func finishPhase(
    _ step: ScenarioStep, seed: UInt64, startTime: Double, savedAnchorMinY: Double? = nil,
    savedAnchorOffset: Double? = nil, workload: PhaseWorkload? = nil
  ) async -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    guard
      let (record, diagnostics) = await probe.endPhase(
        savedAnchorMinY: savedAnchorMinY, savedAnchorOffset: savedAnchorOffset)
    else {
      return failedPhase(step, reason: "probe phase was not active")
    }
    let result = evaluator.evaluate(seed: seed, phase: record)
    phase.maxDeviation = result.maxDeviation
    phase.sampleCount = result.sampleCount
    phase.coveredFrames = result.coveredFrames
    phase.expectedFrames = result.expectedFrames
    phase.travel = Self.travel(of: record.samples)
    phase.seconds = now - startTime
    phase.failures = result.failures.map(\.description) + (workload?.failures ?? [])
    phase.inconclusive = result.inconclusive.map(\.description) + (workload?.inconclusive ?? [])
    phase.handoffs = result.handoffs.count
    phase.startAnchor = record.samples.first?.topAnchor
    if let workload {
      phase.requirements = workload.requirements.map { SpikeRequirement(name: $0.name, met: $0.check(record)) }
      for requirement in phase.requirements where !requirement.met {
        phase.inconclusive.append("required but not observed: \(requirement.name)")
      }
    }
    if record.checksSecondaryAnchor {
      // Reported with the requirements; a missing secondary already fails the phase (missingAnchor).
      phase.requirements.append(
        SpikeRequirement(name: "secondary anchor picked", met: !diagnostics.secondaryUnavailable))
    }
    phase.addGesture(of: record, result: result)
    phase.status = !phase.failures.isEmpty ? .failed : (phase.inconclusive.isEmpty ? .passed : .inconclusive)
    if record.kind == .drag || record.kind == .fling {
      phase.addHitchEvidence(of: record, result: result)
    }
    if let faultIndex = diagnostics.faultSampleIndex {
      phase.fault = SpikePhaseFault(
        sampleIndex: faultIndex, inHitchWindow: result.excusedSamples.contains(faultIndex),
        detectedAtSample: (result.failures + result.inconclusive).compactMap(\.sampleIndex).filter { $0 >= faultIndex }
          .min(), verdict: phase.status.rawValue)
    }
    phase.diagnostics = diagnostics
    if configuration.dumpSamples {
      phase.samples = record.samples
      phase.judgeInput = ProbeJudgeInput(record)
    }
    if probe.hitch.activeSeconds > 0 {
      report.hitchMillisecondsPerSecond = probe.hitch.millisecondsPerSecond
      report.hitchMeasuredSeconds = probe.hitch.activeSeconds
    }
    if let workload { updateSeed { $0.requestedMutations += workload.requested } }
    return phase
  }

  func failedPhase(_ step: ScenarioStep, reason: String) -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    phase.status = .failed
    phase.failures = [reason]
    return phase
  }

  func inconclusivePhase(_ step: ScenarioStep, reason: String) -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    phase.status = .inconclusive
    phase.inconclusive = [reason]
    return phase
  }

  static func travel(of samples: [ProbeSample]) -> Double {
    var total = 0.0
    var previous: AnchorObservation?
    for sample in samples {
      if let current = sample.topAnchor, let y = current.minY, let last = previous, last.rowID == current.rowID,
        let lastY = last.minY
      {
        total += abs(y - lastY)
      }
      previous = sample.topAnchor
    }
    return total
  }
}

extension SpikePhaseReport {
  /// Drag and fling: the gesture record; fling: the deceleration judgement and post-change stalls.
  mutating func addGesture(of record: ProbePhaseRecord, result: ProbePhaseResult) {
    if record.kind == .fling {
      excusedSamples = result.excusedSamples.count
      stalledSamples = result.stalledSamples.count
      maxEnvelopeWidth = result.maxEnvelopeWidth
      liftIndex = record.liftIndex
      decayPerMillisecond = result.decayPerMillisecond
      postChangeStalls = PostChangeStalls(
        record: record, stalled: result.stalledSamples, observedChanges: result.observedChanges,
        unexcused: result.unexcusedStalls)
    }
    if record.kind == .drag || record.kind == .fling {
      delivered = record.gesture?.panBegan ?? false
      gesture = record.gesture
    }
  }

  /// Interactions: whether the attempt is inconclusive only because of hitch or stall windows, with the
  /// evidence (late intervals above `FlingJudge`'s 1.5x the median from the lift on, stalls). Unmet
  /// requirements or any other reason make it an ordinary inconclusive.
  mutating func addHitchEvidence(of record: ProbePhaseRecord, result: ProbePhaseResult) {
    let timestamps = record.samples[(record.liftIndex ?? 0)...].map(\.timestamp)
    let intervals = zip(timestamps.dropFirst(), timestamps).map { $0 - $1 }
    let median = intervals.sorted().dropFirst(intervals.count / 2).first ?? 0
    let late = median > 0 ? intervals.filter { $0 > 1.5 * median } : []
    let stalls = result.stalledSamples.count - result.unexcusedStalls.count
    let longest = median > 0 ? (intervals.max() ?? 0) / median : 0
    hitchEvidence =
      "late intervals \(late.count) (longest \(String(format: "%.1f", longest))x the median), stalls \(stalls)"
    let reasons = result.inconclusive.map(\.reason)
    hitchWindowInconclusive =
      status == .inconclusive && !reasons.isEmpty && reasons.allSatisfy(\.isHitchWindowInconclusive)
      && inconclusive.count == result.inconclusive.count && failures.isEmpty && (!late.isEmpty || stalls > 0)
    touchGapInconclusive = status == .inconclusive && reasons.contains(.touchGapBeforeLift)
  }

  /// The attempt for `InteractionAttempts`: a skipped one is final like a failure.
  var attemptOutcome: InteractionAttempts.Outcome {
    switch status {
    case .passed: .passed
    case .failed, .skipped: .failed
    case .inconclusive: .inconclusive(touchGap: touchGapInconclusive, hitchWindowOnly: hitchWindowInconclusive)
    }
  }
}
