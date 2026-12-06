import Foundation

/// Pure evaluation of probe samples against the binding anchor semantics of plan 4.5 (d).
public struct DeviationEvaluator: Sendable {
  /// Maximum allowed deviation over all frames, points (inclusive).
  public var threshold = 1.0
  /// A phase needs at least this fraction of expected frames, or the probe is considered dead.
  public var minimumSampleFraction = 0.9
  /// Fling: predicted per-frame displacement above which a stopped anchor counts as killed momentum.
  public var killThreshold = 0.5
  /// Fling: the phase must end with the predicted per-frame displacement below this.
  public var stopThreshold = 0.5

  public init() {}

  public func evaluate(seed: UInt64, phases: [ProbePhaseRecord]) -> ProbeEvaluationReport {
    ProbeEvaluationReport(seed: seed, phases: phases.map { evaluate(seed: seed, phase: $0) })
  }

  public func evaluate(seed: UInt64, phase: ProbePhaseRecord) -> ProbePhaseResult {
    var context = PhaseContext(seed: seed, phase: phase)
    let covered = phase.coveredFrames ?? phase.samples.count
    if phase.samples.isEmpty {
      context.fail(.noSamples, anchor: "top", sample: nil)
    } else if Double(covered) < minimumSampleFraction * Double(phase.expectedFrames) {
      context.fail(
        .insufficientSamples(observed: covered, expected: phase.expectedFrames), anchor: "top", sample: nil)
    }
    if !phase.samples.isEmpty {
      switch phase.kind {
      case .idle, .resolves, .topInserts, .gapLoad, .expandBelowAnchor, .mute, .dynamicType:
        evaluateStatic(&context, anchor: \.topAnchor, label: "top")
      case .scriptedScroll: evaluateScripted(&context)
      case .drag: evaluateDrag(&context)
      case .fling: evaluateFling(&context)
      case .relaunchRestore: evaluateRestore(&context)
      }
      if phase.checksSecondaryAnchor && phase.kind.isStatic {
        evaluateStatic(&context, anchor: \.secondaryAnchor, label: "secondary")
      }
    }
    return ProbePhaseResult(
      stepIndex: phase.stepIndex, kind: phase.kind, sampleCount: phase.samples.count, coveredFrames: covered,
      expectedFrames: phase.expectedFrames, maxDeviation: context.maxDeviation, failures: context.failures)
  }

  // MARK: Presence

  /// Checks that the observation exists, is non-zero and has a position. Returns its minY when usable.
  private func present(
    _ observation: AnchorObservation?, _ context: inout PhaseContext, label: String, sample: Int
  ) -> Double? {
    guard let observation, let minY = observation.minY else {
      context.fail(.missingAnchor, anchor: label, sample: sample)
      return nil
    }
    guard observation.height > 0 else {
      context.fail(.zeroSizedAnchor, anchor: label, sample: sample)
      return nil
    }
    return minY
  }

  // MARK: Static phases: |y - y0|

  private func evaluateStatic(
    _ context: inout PhaseContext, anchor keyPath: KeyPath<ProbeSample, AnchorObservation?>, label: String
  ) {
    var pinned: TimelineRowID?
    var baseline: Double?
    for (index, sample) in context.phase.samples.enumerated() {
      let observation = sample[keyPath: keyPath]
      if let id = observation?.rowID {
        if let pinned, pinned != id {
          context.fail(.illegalRepick, anchor: label, sample: index)
          return
        }
        pinned = id
      }
      guard let minY = present(observation, &context, label: label, sample: index), let observation else { continue }
      if !context.phase.viewport.isVisible(minY: minY, height: observation.height) {
        context.fail(.anchorLeftViewport, anchor: label, sample: index)
      }
      guard let y0 = baseline else {
        baseline = minY
        continue
      }
      context.record(abs(minY - y0), threshold: threshold, anchor: label, sample: index)
    }
  }

  // MARK: Scripted scroll: |y - (y0 - sum of intended deltas)|

  private func evaluateScripted(_ context: inout PhaseContext) {
    var pinned: TimelineRowID?
    var predicted: Double?
    var height = 0.0
    for (index, sample) in context.phase.samples.enumerated() {
      // Advance the prediction by this sample's intended delta before looking at the observation.
      predicted = predicted.map { $0 - sample.intendedScrollDelta }
      guard let observation = sample.topAnchor else {
        context.fail(.missingAnchor, anchor: "top", sample: index)
        continue
      }
      if let pinnedID = pinned, pinnedID != observation.rowID {
        if let predictedY = predicted, context.phase.viewport.isVisible(minY: predictedY, height: height) {
          context.fail(.illegalRepick, anchor: "top", sample: index)
          return
        }
        predicted = nil
      }
      pinned = observation.rowID
      guard let minY = present(observation, &context, label: "top", sample: index) else { continue }
      height = observation.height
      guard let predictedY = predicted else {
        predicted = minY
        continue
      }
      checkScrollingPosition(
        &context, observedY: minY, predictedY: predictedY, height: height, sample: index)
    }
  }

  // MARK: Real drag: anchor.minY - fingerY constant once the content follows the finger (`FingerLock`)

  private func evaluateDrag(_ context: inout PhaseContext) {
    var pinned: TimelineRowID?
    var lock = FingerLock()
    var height = 0.0
    var reportedNotFollowing = false
    for (index, sample) in context.phase.samples.enumerated() {
      guard let fingerY = sample.fingerY else {
        context.fail(.missingFinger, anchor: "top", sample: index)
        continue
      }
      guard let observation = sample.topAnchor else {
        context.fail(.missingAnchor, anchor: "top", sample: index)
        continue
      }
      if let pinnedID = pinned, pinnedID != observation.rowID {
        if let predictedY = lock.predictedY(fingerY: fingerY),
          context.phase.viewport.isVisible(minY: predictedY, height: height)
        {
          context.fail(.illegalRepick, anchor: "top", sample: index)
          return
        }
        lock.repick()
      }
      pinned = observation.rowID
      guard let minY = present(observation, &context, label: "top", sample: index) else { continue }
      height = observation.height
      switch lock.update(minY: minY, fingerY: fingerY) {
      case .waiting(let fingerTravel):
        if abs(fingerTravel) > FingerLock.maximumSlop && !reportedNotFollowing {
          reportedNotFollowing = true
          context.fail(.contentDidNotFollowFinger, anchor: "top", sample: index)
        }
      case .locked(let leadExcess):
        context.record(leadExcess, threshold: threshold, anchor: "top", sample: index)
      case .tracking(let predictedY):
        checkScrollingPosition(&context, observedY: minY, predictedY: predictedY, height: height, sample: index)
      }
    }
  }

  // MARK: Fling: d_t vs d_{t-1} * k^dt

  private func evaluateFling(_ context: inout PhaseContext) {
    guard let decay = context.phase.decayPerMillisecond else {
      context.fail(.missingDecayFactor, anchor: "top", sample: nil)
      return
    }
    var tracker = FlingTracker()
    for (index, sample) in context.phase.samples.enumerated() {
      guard flingStep(&context, &tracker, index: index, sample: sample, decay: decay) else { return }
    }
    if let displacement = tracker.previousDisplacement, abs(displacement) > stopThreshold {
      context.fail(.decelerationDidNotFinish, anchor: "top", sample: context.phase.samples.count - 1)
    }
  }

  /// One fling sample. Returns `false` when evaluation of the phase must stop.
  private func flingStep(
    _ context: inout PhaseContext, _ tracker: inout FlingTracker, index: Int, sample: ProbeSample, decay: Double
  ) -> Bool {
    let elapsedMs = tracker.previousTime.map { (sample.timestamp - $0) * 1_000 } ?? 0
    let predicted = tracker.previousDisplacement.map { $0 * pow(decay, elapsedMs) }
    guard let observation = sample.topAnchor else {
      context.fail(.missingAnchor, anchor: "top", sample: index)
      return true
    }
    if let pinnedID = tracker.pinned, pinnedID != observation.rowID {
      if let previousY = tracker.previousY, let predicted,
        context.phase.viewport.isVisible(minY: previousY + predicted, height: tracker.height)
      {
        context.fail(.illegalRepick, anchor: "top", sample: index)
        return false
      }
      // Velocity is shared by all rows: carry the decayed displacement over to the new anchor.
      tracker.previousDisplacement = predicted
      tracker.previousY = nil
    }
    tracker.pinned = observation.rowID
    guard let minY = present(observation, &context, label: "top", sample: index) else { return true }
    tracker.height = observation.height
    defer {
      tracker.previousY = minY
      tracker.previousTime = sample.timestamp
    }
    guard let lastY = tracker.previousY else { return true }
    let displacement = minY - lastY
    if let predicted {
      checkScrollingPosition(
        &context, observedY: minY, predictedY: lastY + predicted, height: tracker.height, sample: index)
      if abs(predicted) > killThreshold && abs(displacement) < 0.05 {
        context.fail(.momentumKilled, anchor: "top", sample: index)
      }
    }
    tracker.previousDisplacement = displacement
    return true
  }

  /// Shared scroll check: deviation from the predicted position, and an observed exit is never
  /// excused while the predicted position is still visible.
  private func checkScrollingPosition(
    _ context: inout PhaseContext, observedY: Double, predictedY: Double, height: Double, sample: Int
  ) {
    let viewport = context.phase.viewport
    if !viewport.isVisible(minY: observedY, height: height) && viewport.isVisible(minY: predictedY, height: height) {
      context.fail(.observedExitWhilePredictedVisible, anchor: "top", sample: sample)
    }
    context.record(abs(observedY - predictedY), threshold: threshold, anchor: "top", sample: sample)
  }

  // MARK: Relaunch restore

  private func evaluateRestore(_ context: inout PhaseContext) {
    guard let saved = context.phase.savedAnchorMinY else {
      context.fail(.anchorNeverAppeared, anchor: "top", sample: nil)
      return
    }
    var appeared = false
    for (index, sample) in context.phase.samples.enumerated() {
      guard let observation = sample.topAnchor, observation.minY != nil, observation.height > 0 else {
        // Before the first appearance a missing anchor is expected; afterwards it is a failure.
        if appeared { _ = present(sample.topAnchor, &context, label: "top", sample: index) }
        continue
      }
      guard let minY = observation.minY else { continue }
      let deviation = abs(minY - saved)
      if !appeared && deviation > threshold {
        context.fail(.restoreAppearedAtWrongPosition(points: deviation), anchor: "top", sample: index)
      }
      appeared = true
      context.record(deviation, threshold: threshold, anchor: "top", sample: index)
    }
    if !appeared { context.fail(.anchorNeverAppeared, anchor: "top", sample: nil) }
  }
}

private struct FlingTracker {
  var pinned: TimelineRowID?
  var previousY: Double?
  var previousTime: Double?
  var previousDisplacement: Double?
  var height = 0.0
}

private struct PhaseContext {
  let seed: UInt64
  let phase: ProbePhaseRecord
  var maxDeviation = 0.0
  var failures: [ProbeFailure] = []

  mutating func fail(_ reason: ProbeFailureReason, anchor: String, sample: Int?) {
    failures.append(
      ProbeFailure(
        seed: seed, stepIndex: phase.stepIndex, kind: phase.kind, anchor: anchor, sampleIndex: sample,
        timestamp: sample.map { phase.samples[$0].timestamp }, reason: reason))
  }

  mutating func record(_ deviation: Double, threshold: Double, anchor: String, sample: Int) {
    maxDeviation = max(maxDeviation, deviation)
    if deviation > threshold {
      fail(.deviationExceeded(points: deviation), anchor: anchor, sample: sample)
    }
  }
}
