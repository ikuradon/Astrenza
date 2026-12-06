import Foundation

/// Pure evaluation of probe samples against the binding anchor semantics of plan 4.5 (d).
public struct DeviationEvaluator: Sendable {
  /// Maximum allowed deviation over all frames, points (inclusive).
  public var threshold = 1.0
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
    // Every committed frame must be sampled: a frame the probe did not see can hide a jump.
    let missing = max(0, phase.expectedFrames - covered) + phase.framesWithoutSample
    if phase.samples.isEmpty {
      context.fail(.noSamples, anchor: "top", sample: nil)
    } else if missing > 0 {
      context.fail(
        .unsampledFrames(missing: missing, expected: phase.expectedFrames + phase.framesWithoutSample), anchor: "top",
        sample: nil)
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
      expectedFrames: phase.expectedFrames, maxDeviation: context.maxDeviation, failures: context.failures,
      inconclusive: context.inconclusive, excusedSamples: context.excusedSamples,
      maxEnvelopeWidth: context.maxEnvelopeWidth, handoffs: context.handoffs)
  }

  // MARK: Presence

  /// Checks that the observation exists, is non-zero and has a position. Returns its minY when usable.
  func present(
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

  /// Shared scroll check: deviation from the predicted position, and an observed exit is never
  /// excused while the predicted position is still visible.
  func checkScrollingPosition(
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

struct PhaseContext {
  let seed: UInt64
  let phase: ProbePhaseRecord
  var maxDeviation = 0.0
  var failures: [ProbeFailure] = []
  var inconclusive: [ProbeFailure] = []
  var excusedSamples: [Int] = []
  var maxEnvelopeWidth = 0.0
  var handoffs: [Int] = []

  /// Records a failure, or (for an inconclusive reason) why the phase cannot be judged.
  mutating func fail(_ reason: ProbeFailureReason, anchor: String, sample: Int?) {
    let failure = ProbeFailure(
      seed: seed, stepIndex: phase.stepIndex, kind: phase.kind, anchor: anchor, sampleIndex: sample,
      timestamp: sample.map { phase.samples[$0].timestamp }, reason: reason)
    if reason.isInconclusive {
      if !inconclusive.contains(where: { $0.reason == reason && $0.anchor == anchor }) { inconclusive.append(failure) }
    } else {
      failures.append(failure)
    }
  }

  mutating func record(_ deviation: Double, threshold: Double, anchor: String, sample: Int) {
    maxDeviation = max(maxDeviation, deviation)
    if deviation > threshold {
      fail(.deviationExceeded(points: deviation), anchor: anchor, sample: sample)
    }
  }
}
