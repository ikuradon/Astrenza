import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Pure evaluation of probe samples against the binding anchor semantics of plan 4.5 (d).
  public struct DeviationEvaluator: Sendable {
    /// Maximum allowed deviation over all frames, points (inclusive).
    public var threshold = 1.0
    /// Fling: predicted per-frame displacement above which a stopped anchor counts as killed momentum.
    public var killThreshold = 0.5
    /// Fling: the phase must end with the predicted per-frame displacement below this.
    public var stopThreshold = 0.5
    /// Fling: samples in a post-change window are never excused (`FlingSampleClasses`), and every failure
    /// the earlier rule finds is kept (`keepEarlierRuleFailures`). Off only in tests, to show what the rule
    /// catches.
    var judgesPostChangeWindows = true
    /// Fling: no row moves against another (`judgeRowGaps`), an extra failure condition. Off only in tests, to show
    /// what the check catches.
    var judgesRowGaps = true
    /// Fling: at a handoff on time the incoming post's own step is judged against the chain's reference
    /// (`incomingSteps`), an extra failure condition. Off only in tests, to show what the check catches.
    var judgesIncomingSteps = true
    /// Fling: what UIKit's release left the first step short by is credited to it as the second step's
    /// reference (`releaseShortfall`). Off only in tests, to show what the credit passes.
    var creditsRelease = true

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
      if interaction { finishInteraction(&context, seed: seed) }
      var result = ProbePhaseResult(
        stepIndex: phase.stepIndex, kind: phase.kind, sampleCount: phase.samples.count, coveredFrames: covered,
        expectedFrames: phase.expectedFrames, maxDeviation: context.maxDeviation, failures: context.failures,
        inconclusive: context.inconclusive, excusedSamples: context.excusedSamples,
        maxEnvelopeWidth: context.maxEnvelopeWidth, handoffs: context.handoffs,
        decayPerMillisecond: context.decayPerMillisecond)
      result.stalledSamples = context.stalledSamples
      result.unexcusedStalls = context.unexcusedStalls
      result.observedChanges = context.windows.observedChanges
      result.postChangeSamples = context.postChangeSamples
      result.batchHandoffs = context.batchHandoffs
      result.illegalHandoffs = context.illegalHandoffs
      result.onsetResidual = context.onsetResidual
      return result
    }

    /// Never weaker than the rule before post-change windows on failures: a fling is also judged without
    /// them, and every failure that judgement finds on a sample the post-change rule did not fail is added
    /// (with its deviation). The two rules judge some samples against different references (the earlier
    /// rule re-seeds at a stall right after a change and judges the catch-up from there; the post-change
    /// rule keeps the last clean state's trajectory), so neither failure set contains the other.
    private func keepEarlierRuleFailures(_ context: inout PhaseContext, seed: UInt64) {
      var earlier = self
      earlier.judgesPostChangeWindows = false
      let result = earlier.evaluate(seed: seed, phase: context.phase)
      let failed = Set(context.failures.map(\.sampleIndex))
      for failure in result.failures where !failed.contains(failure.sampleIndex) {
        context.failures.append(failure)
        if case .deviationExceeded(let points) = failure.reason {
          context.maxDeviation = max(context.maxDeviation, points)
        }
      }
    }

    /// Drag and fling, after the judgement: a fling keeps the earlier rule's failures; then a
    /// content-did-not-follow failure that is the only failure of the phase, in a phase judged in full (no
    /// inconclusive reason), whose late pan begin qualifies (`LatePanBegin`), is inconclusive instead
    /// (`latePanBegin`).
    private func finishInteraction(_ context: inout PhaseContext, seed: UInt64) {
      if context.phase.kind == .fling && judgesPostChangeWindows { keepEarlierRuleFailures(&context, seed: seed) }
      guard context.failures.count == 1, context.failures[0].reason == .contentDidNotFollowFinger,
        context.inconclusive.isEmpty,
        let delay = LatePanBegin.qualifyingDelay(context.phase, windows: context.windows)
      else { return }
      let failure = context.failures.removeFirst()
      context.fail(.latePanBegin(delayFrames: delay), anchor: failure.anchor, sample: failure.sampleIndex)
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

    // MARK: Real drag

    private func evaluateDrag(_ context: inout PhaseContext) {
      let chain = buildChain(&context)
      context.keep(chain)
      checkRowsSeenOnce(&context)
      checkInteractionWindows(&context, chain: chain)
      judgeFingerLocked(&context, chain: chain, range: context.phase.samples.indices)
    }

    /// Interactions: a handoff frame in a mutation window, or an observed height change outside every
    /// window, cannot be judged against an independent reference (inconclusive, the interaction is repeated).
    /// A handoff at a batch that changed the old anchor's height is measured on the new anchor itself
    /// (`AnchorChain.batchHandoffs`) and needs none.
    func checkInteractionWindows(_ context: inout PhaseContext, chain: AnchorChain) {
      if let first = context.windows.unattributed.first {
        context.fail(.unattributedHeightChange, anchor: "top", sample: first)
      }
      if let handoff = chain.handoffs.first(where: { context.windows[$0] && !chain.batchHandoffs.contains($0) }) {
        context.fail(.mutationOverlaps(.handoff), anchor: "top", sample: handoff)
      }
    }

    /// The first touched sample against the commit right before the touch-down: the content does not move
    /// before the pan begins. It seeds the drag, so it must be judged against that independent reference:
    /// a first sample in a mutation window (a batch, or a presentation change observed against the pre-touch
    /// commit), or one whose reference is affected by a batch, missing, or already inside the pan, is
    /// inconclusive.
    private func judgeFirstTouchedSample(
      _ context: inout PhaseContext, chain: AnchorChain, pan: (frame: Int, y: Double)?
    ) {
      let samples = context.phase.samples
      guard let first = samples.first else { return }
      if context.windows[0] {
        context.fail(.mutationOverlaps(.firstSample), anchor: "top", sample: 0)
        return
      }
      guard let y = chain.positions[0], let anchor = first.topAnchor else { return }
      guard let before = context.phase.preTouchSample, !context.windows.beforeStartAffected,
        pan.map({ $0.frame > first.frame }) ?? true, let row = before.uniqueRow(anchor.rowID)
      else {
        context.fail(.mutationOverlaps(.firstSample), anchor: "top", sample: 0)
        return
      }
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
          FingerLock.notFollowing(
            finger: finger, touchDown: touchDown, frame: samples[index].frame, panFrame: pan?.frame)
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
    var unexcusedStalls: [Int] = []
    var postChangeSamples: [Int] = []
    var maxEnvelopeWidth = 0.0
    var handoffs: [Int] = []
    var batchHandoffs: [Int] = []
    var illegalHandoffs: [Int] = []
    var decayPerMillisecond: Double?
    var onsetResidual: Double?

    /// The chain's handoffs and how each was judged.
    mutating func keep(_ chain: AnchorChain) {
      handoffs = chain.handoffs
      batchHandoffs = chain.batchHandoffs
      illegalHandoffs = chain.illegalHandoffs
    }

    /// Records a failure, or (for an inconclusive reason) why the phase cannot be judged.
    mutating func fail(_ reason: ProbeFailureReason, anchor: String, sample: Int?) {
      let failure = ProbeFailure(
        seed: seed, stepIndex: phase.stepIndex, kind: phase.kind, anchor: anchor, sampleIndex: sample,
        timestamp: sample.map { phase.samples[$0].timestamp }, reason: reason)
      if reason.isInconclusive {
        if !inconclusive.contains(where: { $0.reason == reason && $0.anchor == anchor }) {
          inconclusive.append(failure)
        }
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
#endif
