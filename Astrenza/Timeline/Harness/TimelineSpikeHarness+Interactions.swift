import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// Real interactions (drag and fling through XCUITest): attempts, the growth gate and fault points.
extension TimelineSpikeHarness {
  /// Attempts of one real interaction (`InteractionAttempts`): a delivered attempt that failed is final; an
  /// attempt that was not delivered or was inconclusive (for example a height change in a hitch window) is
  /// repeated, three attempts that count at most, a touch-gap attempt not counted, six in all. With
  /// `-TimelineHitchRetries N` (CI), an attempt that is inconclusive only because of a hitch or stall window
  /// (`SpikePhaseReport.hitchWindowInconclusive`) gets up to N further attempts; nothing else does.
  static let maximumHitchRetries = InteractionAttempts.maximum - InteractionAttempts.counted
  /// Seconds after the lift at which a mid-fling fault is injected (deceleration well under way).
  static let flingFaultDelay = 0.3
  /// Interactions: no height change in the first samples after touch-down.
  static let touchDownClearance = 6
  /// Fling: no height change until this long after the lift (onset), or once the list moves slower than
  /// `flingGrowthMinimumSpeed` points per sample (stopping range).
  static let liftClearance = 0.25
  static let flingGrowthMinimumSpeed = 1.5

  func runInteractionStep(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, request: SpikeInteractionRequest?
  ) async -> SpikePhaseReport {
    guard configuration.interactive else {
      return SpikePhaseReport(stepIndex: step.index, kind: step.phase)
        .skipping("real \(step.phase.rawValue) needs XCUITest (-TimelineInteractive YES)")
    }
    guard var request else { return failedPhase(step, reason: "no viewport") }
    var attempts: [SpikePhaseReport] = []
    var outcomes: [InteractionAttempts.Outcome] = []
    let hitchRetries = min(max(configuration.hitchRetries, 0), Self.maximumHitchRetries)
    for attempt in 1...InteractionAttempts.maximum {
      request.attempt = attempt
      var phase = await runInteraction(step, store: store, seed: seed, request: request)
      outcomes.append(phase.attemptOutcome)
      let counted = outcomes.filter(\.countsAsAttempt).count
      if !InteractionAttempts.repeats(after: outcomes, hitchRetries: hitchRetries) {
        phase.attempts = attempts
        phase.hitchRetries = max(0, counted - InteractionAttempts.counted)
        return phase
      }
      report.notes.append(
        "seed \(seed) step \(step.index) \(request.kind.rawValue) attempt \(attempt) inconclusive"
          + (phase.touchGapInconclusive ? " (touch gap, not counted)" : "")
          + (!phase.touchGapInconclusive && counted >= InteractionAttempts.counted
            ? " (hitch window: \(phase.hitchEvidence ?? "?"))" : "") + ": "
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
    // The touch-down starts away from earlier batches: the commit before it is the first sample's
    // reference and must lie outside every mutation window.
    _ = await wait(timeout: 1) { [probe] in (probe.commitsSinceLayoutChange ?? .max) > Self.quietCommits }
    let times = InteractionTimes()
    armTouch(
      times,
      spec: ProbePhaseSpec(stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: false, viewport: viewport))
    defer {
      (probe.finger.onTouchBegan, probe.finger.onTouchEnded) = (nil, nil)
      probe.capturesIdleRows = false
      growthWindowOpen = nil
      stopHoldRecording(store)
    }
    // Fling: the list's momentum hold is recorded from before the touch-down.
    let recorder = request.kind == .fling ? startHoldRecording(store) : nil
    publishRequest(request)
    let workload = PhaseWorkload(step: step.index)
    currentWorkload = workload
    defer { currentWorkload = nil }
    let performed = await wait(timeout: 120) { times.start != nil }
    publishRequest(nil)
    guard performed, let startTime = times.start else {
      return failedPhase(step, reason: "\(request.kind.rawValue) was not performed within 120 s")
    }
    growthPlacement = step.growthPlacement
    growthWindowOpen = { [weak self] in self?.interactionAllowsGrowth(request, times: times) ?? false }
    // Drag: offsets from touch-down. Fling: offsets from the lift (growth during the deceleration).
    var actions = timedActions(step, store: store, workload: workload)
    var exercise = recorder.map { holdExerciseActions(step, workload: workload, recorder: $0) } ?? TimedActions()
    var fired: [Double] = []
    stepTick = { [weak self] now in
      if let origin = request.kind == .drag ? times.start : times.lift {
        fired += actions.fire(elapsed: now - origin).map { _ in now }
        fired += exercise.fire(elapsed: now - origin).map { _ in now }
      }
      self?.interactionFault(kind: request.kind, times: times, now: now)
    }
    _ = await wait(timeout: request.kind == .drag ? 30 : 15) { [weak self] in
      self?.interactionEnded(request.kind, minimum: startTime + step.duration, liftTime: times.lift) ?? true
    }
    stepTick = nil
    growthPlacement = .none
    growthWindowOpen = nil
    let interactionEnd = request.kind == .drag ? (times.lift ?? now) : probe.lastMotionTimestamp
    let dropped = checkActions(&actions, fired: fired, end: interactionEnd, step: step, workload: workload)
    var phase = await finishInteractionPhase(
      step, seed: seed, startTime: startTime, workload: workload, recorder: recorder)
    phase.droppedInjections = dropped
    rearmFaultIfHidden(phase, seed: seed)
    await settle()
    phase.seconds = now - startTime
    return phase
  }

  /// Injected growth the gate never let through is dropped (returned, reported); the interaction must still
  /// have exercised some, and no action may fire after it ended.
  private func checkActions(
    _ actions: inout TimedActions, fired: [Double], end: Double, step: ScenarioStep, workload: PhaseWorkload
  ) -> Int {
    let dropped = actions.dropGated()
    if !actions.isEmpty || fired.contains(where: { $0 > end + 1e-6 }) {
      workload.inconclusive.append("a timed action fired after the interaction ended or not at all")
    }
    if !step.injectedGrowth.isEmpty && dropped == step.injectedGrowth.count {
      workload.inconclusive.append("no injected growth found a sample where it could be judged")
    }
    return dropped
  }

  /// Starts the phase at touch-down and records the lift. Until touch-down the probe keeps the rows of
  /// each idle commit: the reference of the first touched sample.
  private func armTouch(_ times: InteractionTimes, spec: ProbePhaseSpec) {
    probe.idleViewport = spec.viewport
    probe.capturesIdleRows = true
    probe.finger.onTouchBegan = { [weak self] in
      guard let self, !self.probe.isPhaseActive else { return }
      self.probe.beginPhase(spec)
      self.probe.capturesIdleRows = false
      times.start = self.probe.frameTimestamp
      if let fault = self.configuration.fault, fault.phase == .first, !self.faultInjected {
        self.injectFault(fault)
      }
    }
    probe.finger.onTouchEnded = { [weak self] in
      guard let self, times.start != nil, times.lift == nil else { return }
      (times.lift, times.liftFrame) = (self.now, self.probe.frameIndex)
    }
  }

  /// Whether a height change may apply now in a real interaction: not in the first samples after
  /// touch-down, not before a drag's content has followed the finger (its lock frame, judged against two
  /// finger references, stays outside every window), not near a drag's lift (from the end of the finger's
  /// travel), not while a fling's finger is down or within `liftClearance` after its lift, not in a
  /// fling's stopping range, and never where a handoff is expected within the window.
  func interactionAllowsGrowth(_ request: SpikeInteractionRequest, times: InteractionTimes) -> Bool {
    guard let startTime = times.start, probe.activeSampleCount >= Self.touchDownClearance,
      !probe.handoffExpected(withinSamples: Self.handoffClearance)
    else { return false }
    switch request.kind {
    case .drag:
      // The driver presses 0.2 s, drags for `duration`, then holds still until the lift.
      return probe.contentFollowed && times.lift == nil && now - startTime < 0.2 + request.duration
    case .fling:
      guard let liftTime = times.lift, !probe.finger.isTouching, now - liftTime >= Self.liftClearance else {
        return false
      }
      return probe.anchorSpeed >= Self.flingGrowthMinimumSpeed
    }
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
  private func interactionFault(kind: SpikeInteractionRequest.Kind, times: InteractionTimes, now: Double) {
    guard let fault = configuration.fault, !faultInjected else { return }
    let (liftTime, liftFrame) = (times.lift, times.liftFrame)
    switch fault.phase {
    case .idle, .first:
      return
    case .incoming:
      if probe.handoffPending { injectIncomingFault(fault) }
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

  /// A fault hidden in a hitch window, in an inconclusive attempt, or behind an earlier failure is
  /// injected again in the next interaction, so the seed has one that the per-frame check sees.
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
}

/// Touch-down and lift of one interaction, as the finger observer reported them.
@MainActor
final class InteractionTimes {
  var start: Double?
  var lift: Double?
  var liftFrame: Int?
}
