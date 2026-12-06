import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// Scenario steps: timed phases, scripted scroll, real interactions and fault injection.
extension TimelineSpikeHarness {
  // MARK: Steps

  func runStep(_ step: ScenarioStep, store: TimelineStore, seed: UInt64) async -> SpikePhaseReport {
    let request: SpikeInteractionRequest?
    switch step.action {
    case .relaunchCheckpoint:
      return checkpoint(step, store: store, seed: seed)
    case .drag(let distance, let duration):
      request = interactionRequest(kind: .drag, distance: distance, duration: duration)
    case .fling(let distance):
      request = interactionRequest(kind: .fling, distance: distance, duration: 0.15)
    case .gapLoad:
      // Unmeasured jump: the gap row straddles the ruler, so the loaded events go above the top anchor.
      let offset = -TimelineLayoutPolicy.gapRowHeight / 2
      if let gapID = store.gapID, let error = await jump(store, to: TimelineAnchor(rowID: gapID, offset: offset)) {
        return failedPhase(step, reason: error)
      }
      return await runTimedPhase(step, store: store, seed: seed)
    default:
      return await runTimedPhase(step, store: store, seed: seed)
    }
    guard configuration.interactive else {
      return SpikePhaseReport(stepIndex: step.index, kind: step.phase)
        .skipping("real \(step.phase.rawValue) needs XCUITest (-TimelineInteractive YES)")
    }
    guard let request else { return failedPhase(step, reason: "no viewport") }
    // A synthesized gesture occasionally arrives as a tap and scrolls nothing; that is not a
    // measurement, so the interaction is requested again (at most three attempts).
    var phase = await runInteraction(step, store: store, seed: seed, request: request)
    for attempt in 2...Self.interactionAttempts where (phase.travel ?? 0) < Self.minimumInteractionTravel {
      report.notes.append(
        "seed \(seed) step \(step.index): \(request.kind.rawValue) scrolled \(phase.travel ?? 0) pt; attempt \(attempt)"
      )
      phase = await runInteraction(step, store: store, seed: seed, request: request)
    }
    return phase
  }

  static let interactionAttempts = 3
  /// Seconds after the lift at which a fling fault is injected (deceleration well under way).
  static let flingFaultDelay = 0.3
  /// Below this anchor travel a real drag or fling is treated as not delivered.
  static let minimumInteractionTravel = 10.0

  /// Static phases and scripted scroll: measured for `step.duration` from the first sample.
  func runTimedPhase(_ step: ScenarioStep, store: TimelineStore, seed: UInt64) async -> SpikePhaseReport {
    guard let viewport, let window = probe.window else { return failedPhase(step, reason: "no viewport") }
    var scroller: ScriptedScroller?
    if case .scriptedScroll(let deltas) = step.action {
      guard let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport) else {
        return failedPhase(step, reason: "no list scroll view found")
      }
      scroller = ScriptedScroller(
        deltas: deltas, scrollView: scrollView, scale: Double(window.screen.scale), probe: probe)
    }
    probe.beginPhase(
      ProbePhaseSpec(
        stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: step.checksSecondaryAnchor,
        viewport: viewport))
    guard await wait(timeout: 3, until: { [probe] in probe.activeSampleCount > 0 }) else {
      return finishPhase(step, seed: seed, startTime: now)
    }
    let startTime = now
    growthPlacement = step.growthPlacement
    var actions = timedActions(step, store: store)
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
      return self.now - startTime >= minimum && scroller?.isFinished ?? true
    }
    _ = await wait(frames: 2)
    stepTick = nil
    probe.hitch.active = false
    growthPlacement = .none
    return finishPhase(step, seed: seed, startTime: startTime)
  }

  /// Real drag or fling: the harness asks XCUITest for the interaction and measures it. Drag is
  /// measured from touch-down to lift; fling from lift until the motion has naturally stopped.
  func runInteraction(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, request: SpikeInteractionRequest
  ) async -> SpikePhaseReport {
    guard let viewport else { return failedPhase(step, reason: "no viewport") }
    let spec = ProbePhaseSpec(stepIndex: step.index, kind: step.phase, checksSecondaryAnchor: false, viewport: viewport)
    var startTime: Double?
    let begin: () -> Void = { [weak self] in
      guard let self, !self.probe.isPhaseActive else { return }
      self.probe.beginPhase(spec)
      startTime = self.probe.frameTimestamp
    }
    switch request.kind {
    case .drag: probe.finger.onTouchBegan = begin
    case .fling: probe.finger.onTouchEnded = begin
    }
    report.state = request.kind == .drag ? .awaitingDrag : .awaitingFling
    report.request = request
    publish()
    let performed = await wait(timeout: 120) { startTime != nil }
    probe.finger.onTouchBegan = nil
    probe.finger.onTouchEnded = nil
    report.state = .running
    report.request = nil
    publish()
    guard performed, let startTime else {
      return failedPhase(step, reason: "\(request.kind.rawValue) was not performed within 120 s")
    }
    growthPlacement = step.growthPlacement
    var actions = timedActions(step, store: store)
    if request.kind == .fling { scheduleFlingFault(in: &actions) }
    stepTick = { now in actions.fire(elapsed: now - startTime) }
    _ = await wait(timeout: request.kind == .drag ? 30 : 15) { [weak self] in
      guard let self else { return true }
      switch request.kind {
      case .drag: return !self.probe.finger.isTouching
      case .fling:
        return self.now - startTime >= step.duration && self.now - self.probe.lastMotionTimestamp >= 0.3
      }
    }
    stepTick = nil
    growthPlacement = .none
    let phase = finishPhase(step, seed: seed, startTime: startTime)
    rearmFaultIfHidden(phase, seed: seed)
    // Unmeasured settle so the next phase starts from rest.
    _ = await wait(timeout: 3) { [weak self] in
      guard let self else { return true }
      return !self.probe.finger.isTouching && self.listIsAtRest()
    }
    return phase
  }

  /// Inside a hitch window a fault may hide in the envelope: inject again in the next fling so the seed
  /// also has an injection that the per-frame check sees.
  private func rearmFaultIfHidden(_ phase: SpikePhaseReport, seed: UInt64) {
    guard let fault = phase.fault, fault.inHitchWindow else { return }
    faultInjected = false
    report.notes.append("seed \(seed) step \(phase.stepIndex): fault landed in a hitch window; injecting again")
  }

  /// Fling fault: mid-deceleration, and only while the list is moving (an undelivered fling is retried).
  private func scheduleFlingFault(in actions: inout TimedActions) {
    guard let fault = configuration.fault, fault.phase == .fling, !faultInjected else { return }
    actions.add(at: Self.flingFaultDelay) { [weak self] in
      guard let self, self.now - self.probe.lastMotionTimestamp < 0.05 else { return }
      self.injectFault(fault)
    }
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

  /// Timed actions of a step, relative to the phase start. Targets resolve against the pinned top anchor.
  func timedActions(_ step: ScenarioStep, store: TimelineStore) -> TimedActions {
    var actions = TimedActions()
    for injection in step.injectedGrowth {
      actions.add(at: injection.offset) { [weak self] in
        guard let id = self?.resolve(injection.target, in: store) else { return }
        store.enqueue(.growth(id, points: injection.points))
      }
    }
    if case .topInserts(let inserts) = step.action {
      for insert in inserts {
        actions.add(at: insert.offset) { [weak self] in
          store.enqueue(.insertAtTop(count: insert.count))
          self?.mutationLog.append(SpikeMutationRecord(kind: .insertAtTop, count: insert.count))
        }
      }
    }
    if let action = startAction(step.action, store: store) {
      actions.add(at: 0, action)
    }
    return actions
  }

  /// The action a step performs once when its phase starts.
  private func startAction(_ action: ScenarioAction, store: TimelineStore) -> (() -> Void)? {
    switch action {
    case .gapLoad(let count):
      return { [weak self] in
        guard let gapID = store.gapID else { return }
        store.enqueue(.loadGap(gapID, count: count))
        self?.mutationLog.append(SpikeMutationRecord(kind: .loadGap, count: count))
      }
    case .expand(let target):
      return { [weak self] in
        guard let id = self?.resolve(target, in: store) else { return }
        store.enqueue(.expand(id))
      }
    case .muteAuthor(let target):
      return { [weak self] in
        guard let id = self?.resolve(target, in: store), let row = store.row(id) else { return }
        store.enqueue(.muteAuthor(authorID: row.event.author.id))
      }
    case .dynamicType(let size):
      return { [weak self] in self?.dynamicTypeSize = size.swiftUI }
    default:
      return nil
    }
  }

  func resolve(_ target: RelativeRowTarget, in store: TimelineStore) -> TimelineRowID? {
    guard let top = probe.pinnedTopID, let topIndex = store.index(of: top),
      let index = target.resolve(topAnchorIndex: topIndex, rowCount: store.rows.count)
    else { return nil }
    return store.rows[index].id
  }

  func finishPhase(
    _ step: ScenarioStep, seed: UInt64, startTime: Double, savedAnchorMinY: Double? = nil
  ) -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    guard let (record, diagnostics) = probe.endPhase(savedAnchorMinY: savedAnchorMinY) else {
      return failedPhase(step, reason: "probe phase was not active")
    }
    let result = evaluator.evaluate(seed: seed, phase: record)
    phase.status = result.passed ? .passed : .failed
    phase.maxDeviation = result.maxDeviation
    phase.sampleCount = result.sampleCount
    phase.coveredFrames = result.coveredFrames
    phase.expectedFrames = result.expectedFrames
    phase.travel = Self.travel(of: record.samples)
    phase.seconds = now - startTime
    phase.failures = result.failures.map(\.description)
    if record.kind == .fling {
      phase.excusedSamples = result.excusedSamples.count
      phase.maxEnvelopeWidth = result.maxEnvelopeWidth
    }
    if let faultIndex = diagnostics.faultSampleIndex {
      phase.fault = SpikePhaseFault(
        sampleIndex: faultIndex, inHitchWindow: result.excusedSamples.contains(faultIndex),
        detectedAtSample: result.failures.compactMap(\.sampleIndex).filter { $0 >= faultIndex }.min())
    }
    phase.diagnostics = diagnostics
    if configuration.dumpSamples { phase.samples = record.samples }
    if probe.hitch.activeSeconds > 0 {
      report.hitchMillisecondsPerSecond = probe.hitch.millisecondsPerSecond
      report.hitchMeasuredSeconds = probe.hitch.activeSeconds
    }
    return phase
  }

  func failedPhase(_ step: ScenarioStep, reason: String) -> SpikePhaseReport {
    var phase = SpikePhaseReport(stepIndex: step.index, kind: step.phase)
    phase.status = .failed
    phase.failures = [reason]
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

  /// Shifts the list's scroll view content (its layer's sublayer transform) for one commit or for the
  /// rest of the seed. The probe must see it through the marker presentation geometry.
  func injectFault(_ fault: SpikeFault) {
    guard let window = probe.window, let viewport,
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
    else {
      report.notes.append("fault injection: no list scroll view found")
      return
    }
    let layer = scrollView.layer
    let original = layer.sublayerTransform
    layer.sublayerTransform = CATransform3DTranslate(original, 0, CGFloat(fault.points), 0)
    probe.faultArmed = true
    faultInjected = true
    let reset = { layer.sublayerTransform = original }
    switch fault.kind {
    case .transient: probe.afterNextSample = reset
    case .permanent: if faultReset == nil { faultReset = reset }
    }
  }
}

/// Actions at offsets (seconds) from a phase start, fired in order from the per-frame tick.
struct TimedActions {
  private var pending: [(offset: Double, run: () -> Void)] = []

  mutating func add(at offset: Double, _ run: @escaping () -> Void) {
    pending.append((offset, run))
    pending.sort { $0.offset < $1.offset }
  }

  mutating func fire(elapsed: Double) {
    while let next = pending.first, next.offset <= elapsed {
      pending.removeFirst()
      next.run()
    }
  }
}

/// Moves the list's scroll view by the scripted delta on each display-link tick, in whole device
/// pixels (so the scroll view cannot round the request), and reports each applied delta to the probe.
@MainActor
final class ScriptedScroller {
  let deltas: [Double]
  private let scrollView: UIScrollView
  private let scale: Double
  private let probe: AnchorProbe
  private var tick = 0
  private var exactTotal = 0.0

  init(deltas: [Double], scrollView: UIScrollView, scale: Double, probe: AnchorProbe) {
    self.deltas = deltas
    self.scrollView = scrollView
    self.scale = scale
    self.probe = probe
  }

  var isFinished: Bool { tick >= deltas.count }

  func step() {
    guard tick < deltas.count else { return }
    let previous = aligned(exactTotal)
    exactTotal += deltas[tick]
    let delta = aligned(exactTotal) - previous
    scrollView.contentOffset.y += CGFloat(delta)
    probe.addIntendedScrollDelta(delta)
    tick += 1
  }

  private func aligned(_ value: Double) -> Double {
    (value * scale).rounded() / scale
  }
}
