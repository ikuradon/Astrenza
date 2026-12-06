import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// Scenario steps: timed phases, scripted scroll, real interactions and fault injection.
extension TimelineSpikeHarness {
  /// Attempts of one real interaction. A delivered attempt that failed is final; an attempt that was not
  /// delivered or was inconclusive (for example a height change in a hitch window) is repeated.
  static let interactionAttempts = 3
  /// Seconds after the lift at which a mid-fling fault is injected (deceleration well under way).
  static let flingFaultDelay = 0.3
  /// Gap setup: the surviving post right below the gap is placed this far below the ruler.
  static let gapSurvivorOffset = 20.0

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
    probe.beginPhase(
      ProbePhaseSpec(
        stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: step.checksSecondaryAnchor,
        viewport: viewport, pinnedTopID: pinned))
    let workload = PhaseWorkload(step: step.index)
    currentWorkload = workload
    defer { currentWorkload = nil }
    guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
      return finishPhase(step, seed: seed, startTime: now, workload: workload)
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
    return finishPhase(step, seed: seed, startTime: startTime, workload: workload)
  }

  /// The setup-validated expansion of `target` at the phase start, required to grow the row.
  private func expansion(
    of target: TimelineRowID, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload
  ) -> () -> Void {
    {
      store.enqueue(.expand(target))
      workload.request(
        SpikeRequestedMutation(step: step.index, offset: 0, kind: "expand", rowID: target.rawValue, points: nil))
      workload.require("expand \(target.rawValue) grows the visible row") { record in
        Self.heightGrowth(of: target, in: record) >= 1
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

  // MARK: Real interactions

  func runInteractionStep(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, request: SpikeInteractionRequest?
  ) async -> SpikePhaseReport {
    guard configuration.interactive else {
      return SpikePhaseReport(stepIndex: step.index, kind: step.phase)
        .skipping("real \(step.phase.rawValue) needs XCUITest (-TimelineInteractive YES)")
    }
    guard var request else { return failedPhase(step, reason: "no viewport") }
    var attempts: [SpikePhaseReport] = []
    for attempt in 1...Self.interactionAttempts {
      request.attempt = attempt
      var phase = await runInteraction(step, store: store, seed: seed, request: request)
      if phase.status != .inconclusive || attempt == Self.interactionAttempts {
        phase.attempts = attempts
        return phase
      }
      report.notes.append(
        "seed \(seed) step \(step.index) \(request.kind.rawValue) attempt \(attempt) inconclusive: "
          + phase.inconclusive.prefix(2).joined(separator: "; "))
      attempts.append(phase)
    }
    return failedPhase(step, reason: "no attempt")
  }

  /// Real drag or fling: the harness asks XCUITest for the interaction and measures it from touch-down.
  /// Drag ends at the lift; fling at the lift and through the deceleration until the motion has stopped.
  func runInteraction(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, request: SpikeInteractionRequest
  ) async -> SpikePhaseReport {
    guard let viewport, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
    probe.observeGestures(of: ProbeGeometry.listScrollView(in: window, viewport: viewport))
    let spec = ProbePhaseSpec(stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: false, viewport: viewport)
    var startTime: Double?
    var liftTime: Double?
    var liftFrame: Int?
    probe.finger.onTouchBegan = { [weak self] in
      guard let self, !self.probe.isPhaseActive else { return }
      self.probe.beginPhase(spec)
      startTime = self.probe.frameTimestamp
    }
    probe.finger.onTouchEnded = { [weak self] in
      guard let self, startTime != nil, liftTime == nil else { return }
      (liftTime, liftFrame) = (self.now, self.probe.frameIndex)
    }
    defer { (probe.finger.onTouchBegan, probe.finger.onTouchEnded) = (nil, nil) }
    publishRequest(request)
    let workload = PhaseWorkload(step: step.index)
    currentWorkload = workload
    defer { currentWorkload = nil }
    let performed = await wait(timeout: 120) { startTime != nil }
    publishRequest(nil)
    guard performed, let startTime else {
      return failedPhase(step, reason: "\(request.kind.rawValue) was not performed within 120 s")
    }
    growthPlacement = step.growthPlacement
    // Drag: offsets from touch-down. Fling: offsets from the lift (growth during the deceleration).
    var actions = timedActions(step, store: store, workload: workload)
    var fired: [Double] = []
    stepTick = { [weak self] now in
      if let origin = request.kind == .drag ? startTime : liftTime {
        fired += actions.fire(elapsed: now - origin).map { _ in now }
      }
      self?.interactionFault(kind: request.kind, liftTime: liftTime, liftFrame: liftFrame, now: now)
    }
    _ = await wait(timeout: request.kind == .drag ? 30 : 15) { [weak self] in
      self?.interactionEnded(request.kind, minimum: startTime + step.duration, liftTime: liftTime) ?? true
    }
    stepTick = nil
    growthPlacement = .none
    let interactionEnd = request.kind == .drag ? (liftTime ?? now) : probe.lastMotionTimestamp
    if !actions.isEmpty || fired.contains(where: { $0 > interactionEnd + 1e-6 }) {
      workload.inconclusive.append("a timed action fired after the interaction ended or not at all")
    }
    var phase = finishPhase(step, seed: seed, startTime: startTime, workload: workload)
    rearmFaultIfHidden(phase, seed: seed)
    await settle()
    phase.seconds = now - startTime
    return phase
  }

  /// Unmeasured settle after an interaction, so the next phase starts from rest.
  private func settle() async {
    _ = await wait(timeout: 3) { [weak self] in
      guard let self else { return true }
      return !self.probe.finger.isTouching && self.listIsAtRest()
    }
  }

  /// Asks XCUITest for `request` (or clears the request) through the published status.
  private func publishRequest(_ request: SpikeInteractionRequest?) {
    switch request?.kind {
    case .drag: report.state = .awaitingDrag
    case .fling: report.state = .awaitingFling
    case nil: report.state = .running
    }
    report.request = request
    publish()
  }

  /// Drag: ends 50 ms after the lift. Fling: at least `minimum` (the step duration from touch-down) and
  /// 0.2 s after the lift, and the list has not moved for 0.3 s.
  private func interactionEnded(_ kind: SpikeInteractionRequest.Kind, minimum: Double, liftTime: Double?) -> Bool {
    guard let liftTime else { return false }
    switch kind {
    case .drag: return now - liftTime > 0.05
    case .fling: return now >= minimum && now - liftTime >= 0.2 && now - probe.lastMotionTimestamp >= 0.3
    }
  }

  /// Fault injection points inside a real interaction (`SpikeFault.Phase`).
  private func interactionFault(kind: SpikeInteractionRequest.Kind, liftTime: Double?, liftFrame: Int?, now: Double) {
    guard let fault = configuration.fault, !faultInjected else { return }
    switch fault.phase {
    case .idle:
      return
    case .handoff:
      if probe.handoffPending { injectFault(fault) }
    case .lift(let frames):
      guard kind == .fling, let liftFrame, probe.frameIndex - liftFrame >= frames + 1 else { return }
      injectFault(fault)
    case .fling:
      guard kind == .fling, let liftTime, now - liftTime >= Self.flingFaultDelay,
        now - probe.lastMotionTimestamp < 0.05
      else { return }
      injectFault(fault)
    }
  }

  /// Inside a hitch window a fault may hide in the envelope, an inconclusive attempt does not judge it,
  /// and a phase may fail earlier for another reason without reaching it: inject again in the next
  /// interaction so the seed also has an injection that the per-frame check sees.
  private func rearmFaultIfHidden(_ phase: SpikePhaseReport, seed: UInt64) {
    guard let fault = phase.fault,
      fault.inHitchWindow || phase.status == .inconclusive || fault.detectedAtSample == nil
    else { return }
    faultInjected = false
    report.notes.append(
      "seed \(seed) step \(phase.stepIndex): fault in a hitch window, inconclusive or not detected; injecting again")
  }

  func interactionRequest(
    kind: SpikeInteractionRequest.Kind, distance: Double, duration: Double
  ) -> SpikeInteractionRequest? {
    guard let viewport else { return nil }
    let low = Double(viewport.minY) + 40
    let high = Double(viewport.maxY) - 40
    let middle = (low + high) / 2
    let clamp = { (value: Double) in min(max(value, low), high) }
    let x = Double(probe.window?.bounds.midX ?? 200)
    return SpikeInteractionRequest(
      kind: kind, x: x, fromY: clamp(middle - distance / 2), toY: clamp(middle + distance / 2), duration: duration)
  }

  func listIsAtRest() -> Bool {
    guard let window = probe.window, let viewport,
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
    else { return true }
    return !scrollView.isDragging && !scrollView.isDecelerating
  }

  // MARK: Finish

  func finishPhase(
    _ step: ScenarioStep, seed: UInt64, startTime: Double, savedAnchorMinY: Double? = nil,
    workload: PhaseWorkload? = nil
  ) -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    guard let (record, diagnostics) = probe.endPhase(savedAnchorMinY: savedAnchorMinY) else {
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
    if record.kind == .fling {
      phase.excusedSamples = result.excusedSamples.count
      phase.stalledSamples = result.stalledSamples.count
      phase.maxEnvelopeWidth = result.maxEnvelopeWidth
      phase.liftIndex = record.liftIndex
      phase.decayPerMillisecond = result.decayPerMillisecond
    }
    if record.kind == .drag || record.kind == .fling {
      phase.delivered = record.gesture?.panBegan ?? false
      phase.gesture = record.gesture
    }
    phase.status = !phase.failures.isEmpty ? .failed : (phase.inconclusive.isEmpty ? .passed : .inconclusive)
    if let faultIndex = diagnostics.faultSampleIndex {
      phase.fault = SpikePhaseFault(
        sampleIndex: faultIndex, inHitchWindow: result.excusedSamples.contains(faultIndex),
        detectedAtSample: (result.failures + result.inconclusive).compactMap(\.sampleIndex).filter { $0 >= faultIndex }
          .min(), verdict: phase.status.rawValue)
    }
    phase.diagnostics = diagnostics
    if configuration.dumpSamples { phase.samples = record.samples }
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

  // MARK: Fault injection

  /// Shifts the list's scroll view content (its layer's sublayer transform) for one commit, for the rest
  /// of the seed, or (coverage) in a commit outside the UI update cycle. The probe must see it through
  /// the marker presentation geometry.
  func injectFault(_ fault: SpikeFault) {
    guard let window = probe.window, let viewport,
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
    else {
      report.notes.append("fault injection: no list scroll view found")
      return
    }
    let layer = scrollView.layer
    let original = layer.sublayerTransform
    let shifted = CATransform3DTranslate(original, 0, CGFloat(fault.points), 0)
    faultInjected = true
    let reset = { layer.sublayerTransform = original }
    switch fault.kind {
    case .transient:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      probe.afterNextSample = reset
    case .permanent:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      if faultReset == nil { faultReset = reset }
    case .coverage:
      // After this update's sample: shift and commit outside the update cycle; undo in the next update.
      probe.afterNextSample = { [weak self] in
        DispatchQueue.main.async {
          layer.sublayerTransform = shifted
          self?.probe.faultArmed = true
          CATransaction.flush()
          self?.pendingFrameAction = reset
        }
      }
    }
  }
}
