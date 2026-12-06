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
      return await runInteractionStep(step, store: store, seed: seed, kind: .drag, distance: distance, duration: duration)
    case .fling(let distance):
      return await runInteractionStep(step, store: store, seed: seed, kind: .fling, distance: distance, duration: 0.15)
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
      actions.add(at: 0) {
        store.enqueue(.expand(target))
        workload.request(
          SpikeRequestedMutation(step: step.index, offset: 0, kind: "expand", rowID: target.rawValue, points: nil))
        workload.require("expand \(target.rawValue) grows the visible row") { record in
          Self.heightGrowth(of: target, in: record) >= 1
        }
      }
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
    if let scroller {
      let missing = scroller.requestIDs.filter { !store.appliedScrollIDs.contains($0) }
      if !missing.isEmpty {
        workload.failures.append(
          "the implementation did not honour \(missing.count) of \(scroller.requestIDs.count) scroll requests")
      }
    }
    return finishPhase(step, seed: seed, startTime: startTime, workload: workload)
  }

  // MARK: Real interactions

  func runInteractionStep(
    _ step: ScenarioStep, store: TimelineStore, seed: UInt64, kind: SpikeInteractionRequest.Kind, distance: Double,
    duration: Double
  ) async -> SpikePhaseReport {
    guard configuration.interactive else {
      return SpikePhaseReport(stepIndex: step.index, kind: step.phase)
        .skipping("real \(step.phase.rawValue) needs XCUITest (-TimelineInteractive YES)")
    }
    guard var request = interactionRequest(kind: kind, distance: distance, duration: duration) else {
      return failedPhase(step, reason: "no viewport")
    }
    var attempts: [SpikePhaseReport] = []
    for attempt in 1...Self.interactionAttempts {
      request.attempt = attempt
      var phase = await runInteraction(step, store: store, seed: seed, request: request)
      if phase.status != .inconclusive || attempt == Self.interactionAttempts {
        phase.attempts = attempts
        return phase
      }
      report.notes.append(
        "seed \(seed) step \(step.index) \(kind.rawValue) attempt \(attempt) inconclusive: "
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
      liftTime = self.now
      liftFrame = self.probe.frameIndex
    }
    defer {
      probe.finger.onTouchBegan = nil
      probe.finger.onTouchEnded = nil
    }
    report.state = request.kind == .drag ? .awaitingDrag : .awaitingFling
    report.request = request
    publish()
    let workload = PhaseWorkload(step: step.index)
    currentWorkload = workload
    defer { currentWorkload = nil }
    let performed = await wait(timeout: 120) { startTime != nil }
    report.state = .running
    report.request = nil
    publish()
    guard performed, let startTime else {
      return failedPhase(step, reason: "\(request.kind.rawValue) was not performed within 120 s")
    }
    growthPlacement = step.growthPlacement
    // Drag: offsets from touch-down. Fling: offsets from the lift (growth during the deceleration).
    var actions = timedActions(step, store: store, workload: workload)
    var fired: [Double] = []
    stepTick = { [weak self] now in
      guard let self else { return }
      switch request.kind {
      case .drag: fired += actions.fire(elapsed: now - startTime).map { _ in now }
      case .fling: if let liftTime { fired += actions.fire(elapsed: now - liftTime).map { _ in now } }
      }
      self.interactionFault(kind: request.kind, liftTime: liftTime, liftFrame: liftFrame, now: now)
    }
    _ = await wait(timeout: request.kind == .drag ? 30 : 15) { [weak self] in
      guard let self else { return true }
      switch request.kind {
      case .drag:
        return liftTime.map { self.now - $0 > 0.05 } ?? false
      case .fling:
        guard let liftTime else { return false }
        return self.now - startTime >= step.duration && self.now - liftTime >= 0.2
          && self.now - self.probe.lastMotionTimestamp >= 0.3
      }
    }
    stepTick = nil
    growthPlacement = .none
    let interactionEnd = request.kind == .drag ? (liftTime ?? now) : probe.lastMotionTimestamp
    if !actions.isEmpty || fired.contains(where: { $0 > interactionEnd + 1e-6 }) {
      workload.inconclusive.append("a timed action fired after the interaction ended or not at all")
    }
    var phase = finishPhase(step, seed: seed, startTime: startTime, workload: workload)
    rearmFaultIfHidden(phase, seed: seed)
    // Unmeasured settle so the next phase starts from rest.
    _ = await wait(timeout: 3) { [weak self] in
      guard let self else { return true }
      return !self.probe.finger.isTouching && self.listIsAtRest()
    }
    phase.seconds = now - startTime
    return phase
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

  /// Inside a hitch window a fault may hide in the envelope: inject again in the next fling so the seed
  /// also has an injection that the per-frame check sees.
  private func rearmFaultIfHidden(_ phase: SpikePhaseReport, seed: UInt64) {
    guard let fault = phase.fault, fault.inHitchWindow || phase.status == .inconclusive else { return }
    faultInjected = false
    report.notes.append("seed \(seed) step \(phase.stepIndex): fault in a hitch window or inconclusive; injecting again")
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

  // MARK: Scripted mutations

  /// Timed actions of a step, relative to the phase start. Targets resolve against the pinned top anchor;
  /// every resolved target becomes a requirement of the phase.
  func timedActions(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> TimedActions {
    var actions = TimedActions()
    for injection in step.injectedGrowth {
      actions.add(at: injection.offset) { [weak self] in
        guard let self else { return }
        let label = "growth \(injection.target) +\(Int(injection.points))"
        guard let id = self.resolve(injection.target, in: store) else {
          workload.inconclusive.append("\(label): no eligible row")
          return
        }
        store.enqueue(.growth(id, points: injection.points))
        workload.request(
          SpikeRequestedMutation(
            step: step.index, offset: injection.offset, kind: "growth", rowID: id.rawValue, points: injection.points))
        if case .visibleBelowTopAnchor = injection.target {
          workload.require("\(label) on visible row \(id.rawValue) observed") { record in
            Self.heightGrowth(of: id, in: record) >= injection.points - 1
          }
        } else {
          workload.require("\(label) on \(id.rawValue) applied in a sampled frame") { record in
            record.samples.contains { $0.changedRows.contains(id) }
          }
        }
      }
    }
    if case .topInserts(let inserts) = step.action {
      for insert in inserts {
        actions.add(at: insert.offset) { [weak self] in
          store.enqueue(.insertAtTop(count: insert.count))
          self?.mutationLog.append(SpikeMutationRecord(kind: .insertAtTop, count: insert.count))
          workload.request(
            SpikeRequestedMutation(
              step: step.index, offset: insert.offset, kind: "insertAtTop", rowID: nil, points: Double(insert.count)))
        }
      }
      workload.require("every top insert applied in a sampled frame") { record in
        let inserted = workload.applied.flatMap(\.inserted)
        let sampled = Set(record.samples.flatMap(\.changedRows).map(\.rawValue))
        return inserted.count == inserts.reduce(0) { $0 + $1.count } && inserted.allSatisfy(sampled.contains)
      }
    }
    if let action = startAction(step, store: store, workload: workload) {
      actions.add(at: 0, action)
    }
    return actions
  }

  /// The action a step performs once when its phase starts.
  private func startAction(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> (() -> Void)? {
    switch step.action {
    case .gapLoad(let count):
      return { [weak self] in
        guard let gapID = store.gapID else {
          workload.inconclusive.append("no gap row")
          return
        }
        store.enqueue(.loadGap(gapID, count: count))
        self?.mutationLog.append(SpikeMutationRecord(kind: .loadGap, count: count))
        workload.request(
          SpikeRequestedMutation(
            step: step.index, offset: 0, kind: "loadGap", rowID: gapID.rawValue, points: Double(count)))
        workload.require("gap \(gapID.rawValue) loaded in a sampled frame") { record in
          record.samples.contains { $0.changedRows.contains(gapID) }
        }
      }
    case .muteAuthor(let target):
      return { [weak self] in
        guard let id = self?.resolve(target, in: store), let row = store.row(id) else {
          workload.inconclusive.append("mute target \(target) not found")
          return
        }
        store.enqueue(.muteAuthor(authorID: row.event.author.id))
        workload.request(SpikeRequestedMutation(step: step.index, offset: 0, kind: "mute", rowID: id.rawValue, points: nil))
      }
    case .dynamicType(let size):
      return { [weak self] in
        self?.dynamicTypeSize = size.swiftUI
        workload.request(
          SpikeRequestedMutation(step: step.index, offset: 0, kind: "dynamicType \(size.rawValue)", rowID: nil, points: nil))
      }
    default:
      return nil
    }
  }

  func resolve(_ target: RelativeRowTarget, in store: TimelineStore) -> TimelineRowID? {
    guard let top = probe.pinnedTopID, let topIndex = store.index(of: top) else { return nil }
    if case .visibleBelowTopAnchor(let rank) = target {
      // Rows below the top anchor whose top is inside the viewport, in store order.
      guard let window = probe.window, let viewport else { return nil }
      let candidates = ProbeGeometry.rowFrames(in: window, viewport: viewport)
        .filter { $0.minY >= Double(viewport.minY) && $0.minY < Double(viewport.maxY) - 1 }
        .compactMap { frame in store.index(of: frame.rowID).map { (index: $0, id: frame.rowID) } }
        .filter { $0.index > topIndex }
        .sorted { $0.index < $1.index }
      guard !candidates.isEmpty else { return nil }
      return candidates[rank % candidates.count].id
    }
    guard let index = target.resolve(topAnchorIndex: topIndex, rowCount: store.rows.count) else { return nil }
    return store.rows[index].id
  }

  /// How much a row's observed height grew after the first sample that applied a change to it.
  static func heightGrowth(of rowID: TimelineRowID, in record: ProbePhaseRecord) -> Double {
    guard let applied = record.samples.firstIndex(where: { $0.changedRows.contains(rowID) })
    else { return 0 }
    let before = record.samples[..<applied].compactMap { $0.observation(of: rowID)?.height }.last
    let after = record.samples[applied...].compactMap { $0.observation(of: rowID)?.height }.max()
    guard let before, let after else { return 0 }
    return after - before
  }

  // MARK: Setups (validated before the phase)

  struct SetupProblem: Error {
    let message: String
  }

  /// Gap load: the gap must lie directly above a visible surviving post, which is the top anchor. Places
  /// the post right below the gap just under the ruler and verifies the geometry before the load.
  func prepareGap(_ store: TimelineStore) async -> Result<TimelineRowID, SetupProblem> {
    guard let gapID = store.gapID, let gapIndex = store.index(of: gapID), gapIndex + 1 < store.rows.count else {
      return .failure(SetupProblem(message: "no gap row with a post below it"))
    }
    let survivor = store.rows[gapIndex + 1].id
    var problem = "not attempted"
    for _ in 0..<3 {
      if let error = await jump(store, to: TimelineAnchor(rowID: survivor, offset: CGFloat(Self.gapSurvivorOffset))) {
        problem = error
        continue
      }
      guard let viewport, let top = probe.currentTopAnchor(viewport: viewport) else {
        problem = "no top anchor after the gap setup"
        continue
      }
      guard top.rowID == survivor else {
        problem = "top anchor is \(top.rowID.rawValue), not the post \(survivor.rawValue) below the gap"
        continue
      }
      if let window = probe.window, let gap = ProbeGeometry.onScreen(gapID, in: window).first,
        Double(gap.frame.maxY) > top.minY + 1
      {
        problem = "the gap is not above the post \(survivor.rawValue)"
        continue
      }
      report.notes.append(
        "gap setup: post \(survivor.rawValue) at offset \(String(format: "%.2f", top.offset)) below gap \(gapID.rawValue)")
      return .success(survivor)
    }
    return .failure(SetupProblem(message: "gap setup failed: \(problem)"))
  }

  /// Expand: a row that actually grows when expanded (long text or a content warning), visible below the
  /// top anchor. Scrolls (unmeasured, validated) so the row right above the target is the top anchor.
  func prepareExpand(_ store: TimelineStore) async -> Result<TimelineRowID, SetupProblem> {
    guard let viewport, let top = probe.currentTopAnchor(viewport: viewport), let topIndex = store.index(of: top.rowID)
    else { return .failure(SetupProblem(message: "no top anchor before the expand setup")) }
    let eligible = store.rows.indices.dropFirst(topIndex + 1).first { index in
      let row = store.rows[index]
      return !row.state.isExpanded && (row.event.body.isLong || row.event.contentWarning != nil)
    }
    guard let targetIndex = eligible else { return .failure(SetupProblem(message: "no expandable row below the anchor")) }
    let target = store.rows[targetIndex].id
    let above = store.rows[targetIndex - 1].id
    if let error = await jump(store, to: TimelineAnchor(rowID: above, offset: 0)) {
      return .failure(SetupProblem(message: "expand setup: \(error)"))
    }
    guard let anchor = probe.currentTopAnchor(viewport: viewport), let anchorIndex = store.index(of: anchor.rowID),
      anchorIndex < targetIndex, let window = probe.window,
      let shown = ProbeGeometry.onScreen(target, in: window).first,
      Double(shown.frame.minY) < Double(viewport.maxY) - 1, Double(shown.frame.minY) >= Double(viewport.minY)
    else {
      return .failure(SetupProblem(message: "expand target \(target.rawValue) is not visible below the top anchor"))
    }
    return .success(target)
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
    if record.kind == .fling {
      phase.excusedSamples = result.excusedSamples.count
      phase.maxEnvelopeWidth = result.maxEnvelopeWidth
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

/// What a phase asked for and what it must have exercised (F7, F12).
@MainActor
final class PhaseWorkload {
  struct Requirement {
    let name: String
    let check: @MainActor (ProbePhaseRecord) -> Bool
  }

  let step: Int
  private(set) var requested: [SpikeRequestedMutation] = []
  private(set) var requirements: [Requirement] = []
  /// Batches applied while the phase ran.
  var applied: [SpikeAppliedMutation] = []
  var inconclusive: [String] = []
  var failures: [String] = []

  init(step: Int) {
    self.step = step
  }

  func request(_ mutation: SpikeRequestedMutation) {
    requested.append(mutation)
  }

  func require(_ name: String, _ check: @escaping @MainActor (ProbePhaseRecord) -> Bool) {
    requirements.append(Requirement(name: name, check: check))
  }
}

/// Actions at offsets (seconds) from a phase start, fired in order from the per-frame tick.
struct TimedActions {
  private var pending: [(offset: Double, run: () -> Void)] = []

  var isEmpty: Bool { pending.isEmpty }
  var pendingCount: Int { pending.count }

  mutating func add(at offset: Double, _ run: @escaping () -> Void) {
    pending.append((offset, run))
    pending.sort { $0.offset < $1.offset }
  }

  /// Fires every due action; returns the offsets fired.
  @discardableResult
  mutating func fire(elapsed: Double) -> [Double] {
    var fired: [Double] = []
    while let next = pending.first, next.offset <= elapsed {
      pending.removeFirst()
      next.run()
      fired.append(next.offset)
    }
    return fired
  }
}

/// Scripted scroll through the shared contract (`TimelineStore.requestScroll(by:)`): one request per
/// display-link tick, in whole device pixels. The probe takes the intended deltas from the applied batches.
@MainActor
final class ScriptedScroller {
  let deltas: [Double]
  private let scale: Double
  private let store: TimelineStore
  private var tick = 0
  private var exactTotal = 0.0
  private(set) var requestIDs: [Int] = []

  init(deltas: [Double], scale: Double, store: TimelineStore) {
    self.deltas = deltas
    self.scale = scale
    self.store = store
  }

  /// Every request was sent and delivered in a batch.
  var isFinished: Bool {
    tick >= deltas.count && requestIDs.allSatisfy(store.deliveredScrollIDs.contains)
  }

  func step() {
    guard tick < deltas.count else { return }
    let previous = aligned(exactTotal)
    exactTotal += deltas[tick]
    let delta = aligned(exactTotal) - previous
    tick += 1
    guard delta != 0 else { return }
    requestIDs.append(store.requestScroll(by: CGFloat(delta)))
  }

  private func aligned(_ value: Double) -> Double {
    (value * scale).rounded() / scale
  }
}
