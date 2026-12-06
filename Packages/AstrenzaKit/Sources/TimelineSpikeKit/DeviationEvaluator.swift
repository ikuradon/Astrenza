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
    let interaction = phase.kind == .drag || phase.kind == .fling
    var context = PhaseContext(
      seed: seed, phase: phase, windows: MutationWindows(record: phase, crossCheckGeometry: interaction))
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
    var result = ProbePhaseResult(
      stepIndex: phase.stepIndex, kind: phase.kind, sampleCount: phase.samples.count, coveredFrames: covered,
      expectedFrames: phase.expectedFrames, maxDeviation: context.maxDeviation, failures: context.failures,
      inconclusive: context.inconclusive, excusedSamples: context.excusedSamples,
      maxEnvelopeWidth: context.maxEnvelopeWidth, handoffs: context.handoffs,
      decayPerMillisecond: context.decayPerMillisecond)
    result.stalledSamples = context.stalledSamples
    return result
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
      if !observation.isVisible(in: context.phase.viewport) {
        context.fail(.anchorLeftViewport, anchor: label, sample: index)
      }
      guard let y0 = baseline else {
        // The baseline has no reference before it: a batch that may present in it makes the phase
        // unjudgeable.
        if context.windows[index] { context.fail(.mutationOverlaps(.baseline), anchor: label, sample: index) }
        baseline = minY
        continue
      }
      context.record(abs(minY - y0), threshold: threshold, anchor: label, sample: index)
    }
  }

  // MARK: Scripted scroll: chain motion = -(sum of intended deltas)

  private func evaluateScripted(_ context: inout PhaseContext) {
    let chain = buildChain(&context)
    context.handoffs = chain.handoffs
    var base: Double?
    var intended = 0.0
    for (index, sample) in context.phase.samples.enumerated() {
      guard let position = chain.positions[index] else {
        base = nil
        continue
      }
      guard let start = base, !chain.startsSegment(index) else {
        base = position
        intended = 0
        continue
      }
      intended += sample.intendedScrollDelta
      context.record(abs(position - start + intended), threshold: threshold, anchor: "top", sample: index)
    }
  }

  // MARK: Real drag

  private func evaluateDrag(_ context: inout PhaseContext) {
    let chain = buildChain(&context)
    context.handoffs = chain.handoffs
    checkInteractionWindows(&context, chain: chain)
    judgeFingerLocked(&context, chain: chain, range: context.phase.samples.indices)
  }

  /// Interactions: a handoff frame in a mutation window, or an observed height change outside every
  /// window, cannot be judged against an independent reference (inconclusive, the interaction is repeated).
  func checkInteractionWindows(_ context: inout PhaseContext, chain: AnchorChain) {
    if let first = context.windows.unattributed.first {
      context.fail(.unattributedHeightChange, anchor: "top", sample: first)
    }
    if let handoff = chain.handoffs.first(where: { context.windows[$0] }) {
      context.fail(.mutationOverlaps(.handoff), anchor: "top", sample: handoff)
    }
  }

  /// The first touched sample against the commit right before the touch-down: the content does not move
  /// before the pan begins. A first sample in a mutation window has no independent reference.
  private func judgeFirstTouchedSample(_ context: inout PhaseContext, chain: AnchorChain, pan: (frame: Int, y: Double)?)
  {
    let samples = context.phase.samples
    guard let first = samples.first else { return }
    if context.windows[0] {
      context.fail(.mutationOverlaps(.firstSample), anchor: "top", sample: 0)
      return
    }
    guard let before = context.phase.preTouchSample, !context.windows.beforeStartAffected,
      pan.map({ $0.frame > first.frame }) ?? true, let anchor = first.topAnchor, let y = chain.positions[0],
      let row = before.uniqueRow(anchor.rowID)
    else { return }
    context.record(abs(y - row.minY), threshold: threshold, anchor: "top", sample: 0)
  }

  /// Finger-locked samples of a real drag (and of a fling before its lift), against the independent
  /// finger and the list's own pan gesture recognizer (see `FingerLock`):
  /// - Until the pan began the content must be still. From the update in which it began until the
  ///   content follows, the observed displacement is judged against `FingerLock.expectedDisplacements`
  ///   (the nearer of the two references; content lagging behind the pan or moving early deviates).
  /// - Lock at content follow: the first displacement is judged the same way; from there on
  ///   `anchor - finger` stays at the lock offset. When the two references disagree by more than the
  ///   threshold, a layout change in that sample is not judged frame by frame (inconclusive).
  /// - The finger travelling `FingerLock.maximumSlop` or more from touch-down while the content is still
  ///   fails, also when the content starts later.
  /// - A gesture the list's recognizer never began is not delivered: inconclusive (the interaction is
  ///   repeated), and the content must still not move.
  func judgeFingerLocked(_ context: inout PhaseContext, chain: AnchorChain, range: Range<Int>) {
    let samples = context.phase.samples
    let gesture = context.phase.gesture
    let touchDown = gesture?.touchDownFingerY ?? samples.first?.fingerY
    let pan = touchDown == nil ? nil : panReference(gesture)
    if pan == nil { context.fail(.gestureNotDelivered, anchor: "top", sample: nil) }
    if range.lowerBound == 0 { judgeFirstTouchedSample(&context, chain: chain, pan: pan) }
    var start: Double?
    var offset: Double?
    var following = false
    var reportedNotFollowing = false
    for index in range {
      guard let finger = samples[index].fingerY else {
        context.fail(.missingFinger, anchor: "top", sample: index)
        continue
      }
      guard let position = chain.positions[index] else { continue }
      guard let base = start, !chain.startsSegment(index) else {
        start = position
        // After a break, a drag that was already following re-locks on the new segment.
        offset = following ? position - finger : nil
        continue
      }
      if let offset {
        context.record(abs(position - (finger + offset)), threshold: threshold, anchor: "top", sample: index)
        continue
      }
      var expected = [0.0]
      if let pan, let touchDown, samples[index].frame >= pan.frame {
        expected = FingerLock.expectedDisplacements(finger: finger, touchDown: touchDown, panBegan: pan.y)
      }
      let moved = position - base
      judgeLockFrame(&context, moved: moved, expected: expected, index: index)
      if abs(moved) > FingerLock.stillTolerance {
        offset = position - finger
        following = true
      } else if !reportedNotFollowing,
        FingerLock.notFollowing(finger: finger, touchDown: touchDown, frame: samples[index].frame, panFrame: pan?.frame)
      {
        reportedNotFollowing = true
        context.fail(.contentDidNotFollowFinger, anchor: "top", sample: index)
      }
    }
  }

  /// A sample before the content follows the finger: `moved` must match one of the `expected`
  /// displacements. When the two references disagree by more than the threshold, a layout change in
  /// that sample cannot be judged frame by frame (inconclusive).
  private func judgeLockFrame(_ context: inout PhaseContext, moved: Double, expected: [Double], index: Int) {
    let deviation = expected.map { abs(moved - $0) }.min() ?? 0
    context.record(deviation, threshold: threshold, anchor: "top", sample: index)
    let ambiguous = (expected.max() ?? 0) - (expected.min() ?? 0) > threshold
    if ambiguous && context.windows[index] {
      context.fail(.mutationOverlaps(.lockFrame), anchor: "top", sample: index)
    }
  }

  /// The frame the list's pan began in and the finger position then; `nil` when it never began.
  private func panReference(_ gesture: GestureRecord?) -> (frame: Int, y: Double)? {
    guard let gesture, gesture.panBegan, let frame = gesture.panBeganFrame, let y = gesture.panBeganFingerY
    else { return nil }
    return (frame, y)
  }

  // MARK: Relaunch restore

  /// A blank or hidden timeline (no row visible in the viewport) may show first. The first sample that
  /// presents any timeline content must show the saved row at the saved position (within the
  /// threshold); from there on the saved row must stay there.
  private func evaluateRestore(_ context: inout PhaseContext) {
    guard let saved = context.phase.savedAnchorMinY else {
      context.fail(.anchorNeverAppeared, anchor: "top", sample: nil)
      return
    }
    var presented = false
    for (index, sample) in context.phase.samples.enumerated() {
      let content = sample.rows.contains(where: \.visible)
      let observation = sample.topAnchor
      let shown = observation.flatMap { $0.minY != nil && $0.height > 0 ? $0 : nil }
      if !presented {
        guard content || shown?.isVisible(in: context.phase.viewport) == true else { continue }
        presented = true
        // The saved row must be what is shown: visible after clipping, not merely positioned there.
        guard let shown, let minY = shown.minY, shown.isVisible(in: context.phase.viewport) else {
          context.fail(.restoreShowedOtherContentFirst, anchor: "top", sample: index)
          return
        }
        let deviation = abs(minY - saved)
        if deviation > threshold {
          context.fail(.restoreAppearedAtWrongPosition(points: deviation), anchor: "top", sample: index)
        }
        context.record(deviation, threshold: threshold, anchor: "top", sample: index)
        continue
      }
      guard let minY = present(observation, &context, label: "top", sample: index) else { continue }
      if observation?.isVisible(in: context.phase.viewport) == false {
        context.fail(.anchorLeftViewport, anchor: "top", sample: index)
      }
      context.record(abs(minY - saved), threshold: threshold, anchor: "top", sample: index)
    }
    if !presented { context.fail(.anchorNeverAppeared, anchor: "top", sample: nil) }
  }
}

struct PhaseContext {
  let seed: UInt64
  let phase: ProbePhaseRecord
  let windows: MutationWindows
  var maxDeviation = 0.0
  var failures: [ProbeFailure] = []
  var inconclusive: [ProbeFailure] = []
  var excusedSamples: [Int] = []
  var stalledSamples: [Int] = []
  var maxEnvelopeWidth = 0.0
  var handoffs: [Int] = []
  var decayPerMillisecond: Double?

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
