import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Fling: a real drag, the lift, and the deceleration after it, judged on the anchor chain
  /// (`AnchorChain`, continuous across handoffs) against an exponential decay with factor `k` per
  /// millisecond (calibrated per phase).
  ///
  /// - Before the lift the content is finger-locked (`DeviationEvaluator.judgeFingerLocked`).
  /// - Rows against each other, an extra failure condition that never passes a phase: over the whole phase, outside
  ///   mutation windows, the measured gap between any two rows seen once in consecutive samples must not range over
  ///   more than the threshold across their run of such samples, across every handoff (`judgeRowGaps`). A sample
  ///   that shows a row more than once is inconclusive (`checkRowsSeenOnce`).
  /// - Onset: the deceleration starts at the last finger-locked sample, chosen from the finger record
  ///   (`FlingOnset.origin`). Its initial velocity is fitted with that start fixed, from the on-time samples
  ///   of the first `onsetSpan` seconds, and every one of those samples is judged against the fitted
  ///   trajectory, so a jump at the onset cannot be absorbed into the model. A mutation window over the lift or
  ///   the onset makes the phase inconclusive (`MutationWindows`).
  /// - Release: UIKit may apply its release a few milliseconds into the first deceleration frame, leaving the
  ///   first step short while the steps after it decay as usual. What every row shows it short by, within bounds,
  ///   is added to it as the second step's per-frame reference (`DeviationEvaluator.releaseShortfall`). That one
  ///   comparison, of the sample two after the origin, is the only one the credit changes, and it lies in the onset
  ///   span; otherwise the second step is judged against the first like any regular frame.
  /// - Touch gap: a touch skipped two or three frames before the lift (`FlingOnset.hasTouchGap`, from the
  ///   finger record and the touching flags only) makes the phase inconclusive, never a pass: the scroll
  ///   view's release velocity then does not come from the motion the probe saw (measured: the first
  ///   deceleration step came out short of the steps after it). Only the start of the deceleration goes
  ///   unjudged: the lift sample is still judged finger-locked when the finger moved into it; the first
  ///   deceleration step is not judged; the model seeds at the first clean on-time sample after it whose
  ///   previous sample is clean and on time too (normally the second step), from the samples alone, with no
  ///   onset fit, and the next on-time sample is judged per frame against that step
  ///   (`FlingWalker.startAfterFirstStep`). Until the seeded model's velocity is valid (`velocitySpan` of
  ///   on-time history), a late frame's or a stall's window exit is not judged against its trajectory and
  ///   re-seeds it: one pixel-aligned step is no reference. Samples before a seed that a late frame, stall,
  ///   mutation window or handoff delays are not judged either; none of these counts as excused. Every other
  ///   sample is judged by the rules below, so a failure there fails the phase.
  /// - Regular frames: `d_t` must match `d_{t-1} * k^dt` within the threshold.
  /// - Handoffs on time: the chain measures the step on the post it hands over; the incoming post, seen once in the
  ///   sample before, is judged too, where its own step puts it against the chain's reference for that sample (the
  ///   per-frame prediction, or the trajectory where the chain is judged on it), within the threshold
  ///   (`incomingSteps`). An extra failure condition.
  /// - Mutation windows (`MutationWindows`) on regular frames: each affected sample, and the first sample
  ///   after the window, is judged by its position against the trajectory of the last clean on-time state
  ///   (which needs a valid motion estimate, else inconclusive); affected positions never update the model
  ///   or its velocity. A mutation window over a hitch window or its exit, or over a handoff, makes the
  ///   phase inconclusive.
  /// - Hitch windows: an interval longer than `lateFactor` x the phase's median frame interval is late,
  ///   and a stall (observed motion below exactly `stallMotion` while more than `stallPredictedMotion` was
  ///   predicted: the deceleration skipped a frame and advances twice in the next) is treated the same.
  ///   The late or stalled sample and the next `windowLength - 1` samples are excused from the per-frame
  ///   check. Each excused sample must lie inside the envelope between the last on-time position and the
  ///   decay trajectory extrapolated from it, widened by the threshold on both sides, and must not move
  ///   against the deceleration. The trajectory needs a valid motion estimate from judged on-time samples
  ///   before the window (the onset velocity, or `velocitySpan` of on-time history); without one the
  ///   window is unevaluable (inconclusive). The first on-time sample after the window is judged by its
  ///   position against that trajectory at every speed, and the model then re-seeds. Off the trajectory in
  ///   the stopping range but inside the envelope (where the list may have come to a physical stop) is
  ///   ambiguous: inconclusive, never a pass.
  /// - Post-change windows (`FlingSampleClasses`): from the sample after an observed presentation change
  ///   (`MutationWindows.observedChanges`, inside a mutation window or not) through at least the third
  ///   sample after it and until the first clean on-time sample, no sample is excused by a late-frame or
  ///   stall window, whatever the stall predictor sees: a stall or near-stall there is visible stutter
  ///   caused by the change. Late, stalled and mutation-affected samples there are judged on the trajectory
  ///   of the last clean state at their own timestamps (more than the threshold off fails); clean on-time
  ///   ones as usual.
  /// - Every excused sample counts against `maximumExcusedFraction`.
  enum FlingJudge {
    static let lateFactor = 1.5
    static let windowLength = 3
    static let maximumExcusedFraction = 0.2
    /// Movement against the deceleration below this counts as none (positions are pixel aligned).
    static let reversalTolerance = 0.01
    /// The on-time velocity behind a trajectory is measured over at least this span of on-time samples
    /// (seconds; up to `velocitySpanLimit`): one pixel-aligned frame alone is off by up to 1/3 pt, which
    /// the trajectory would carry across the whole hitch window.
    static let velocitySpan = 0.05
    static let velocitySpanLimit = 0.12

    /// Onset fit: on-time samples within this many seconds after the lift, at least this many.
    static let onsetSpan = 0.2
    static let minimumOnsetSamples = 4

    /// Release credit (`DeviationEvaluator.releaseShortfall`): the first step's shortfall must show against
    /// each of this many steps after it, agree among them within `releaseAgreement` points (one pixel on a 3x
    /// screen), be at least `releaseMinimum` points, and be at most what `releaseDelay` seconds at the fitted
    /// speed cover. The recorded release was 2.1 ms late (fitted with a free start) and its first step 1.0 to
    /// 1.2 pt short at 0.44 pt/ms, 2.6 ms of travel, its shortfalls 0.23 pt apart; flings without one show at
    /// most 0.2 pt from pixel rounding.
    static let releaseSteps = 3
    static let releaseAgreement = 1.0 / 3
    static let releaseMinimum = 0.5
    static let releaseDelay = 0.003

    /// Distance travelled after `elapsedMs` per unit initial velocity (points per ms) under the decay.
    static func decayShape(elapsedMs: Double, decay: Double) -> Double {
      guard elapsedMs > 0 else { return 0 }
      return decay < 1 ? (1 - pow(decay, elapsedMs)) / -log(decay) : elapsedMs
    }

    /// A stall: the observed per-frame motion is below this (points, exactly; no visibility allowance, only
    /// `geometryNoise`, so a one-pixel step of 1/3 pt on a 3x screen is motion) ...
    static let stallMotion = 1.0 / 3
    /// Floating-point noise of differences of pixel-aligned positions (far below any pixel).
    static let geometryNoise = 1e-9
    /// ... while the predicted motion of that frame exceeds this (points).
    static let stallPredictedMotion = 0.5

    /// Median interval between samples, seconds (the phase's frame duration).
    static func medianInterval(timestamps: [Double]) -> Double {
      let intervals = zip(timestamps.dropFirst(), timestamps).map { $0 - $1 }.sorted()
      return intervals.isEmpty ? 0 : intervals[intervals.count / 2]
    }

    /// Which samples are excused: a late sample and the `windowLength - 1` samples after it. Sample 0 has
    /// no interval and is never excused.
    static func excusedSamples(timestamps: [Double]) -> [Bool] {
      guard timestamps.count > 2 else { return Array(repeating: false, count: timestamps.count) }
      let intervals = zip(timestamps.dropFirst(), timestamps).map { $0 - $1 }
      let median = medianInterval(timestamps: timestamps)
      var excused = Array(repeating: false, count: timestamps.count)
      for (offset, interval) in intervals.enumerated() where interval > lateFactor * median {
        for index in (offset + 1)..<min(offset + 1 + windowLength, timestamps.count) {
          excused[index] = true
        }
      }
      return excused
    }
  }

  /// Last on-time state of a fling: position, velocity (points per millisecond) and displacement.
  struct FlingState {
    var index: Int
    var y: Double
    var time: Double
    var velocity: Double
    var displacement: Double
    /// The velocity is a valid independent estimate (onset velocity, or `velocitySpan` of judged history).
    var validVelocity: Bool
    /// `displacement` is one clean frame (the next sample may be judged per frame); `false` after a window
    /// exit or a re-seed, whose displacement spans an unjudged or affected sample.
    var perFrame = true

    /// Position on the decay trajectory at `time` (exponential velocity decay with `decay` per ms).
    func trajectory(at time: Double, decay: Double) -> Double {
      let elapsed = (time - self.time) * 1_000
      guard decay < 1 else { return y + velocity * elapsed }
      return y + velocity * (1 - pow(decay, elapsed)) / -log(decay)
    }
  }

  extension DeviationEvaluator {
    func evaluateFling(_ context: inout PhaseContext) {
      let samples = context.phase.samples
      let chain = buildChain(&context)
      context.keep(chain)
      checkRowsSeenOnce(&context)
      judgeRowGaps(&context)
      guard context.phase.gesture?.panBegan == true, let lift = context.phase.liftIndex, lift < samples.count, lift > 0
      else {
        // Not delivered to the list, or the lift was never seen inside the phase: judged as a drag only
        // (the content must not move without the gesture), never a pass.
        judgeFingerLocked(&context, chain: chain, range: samples.indices)
        if context.phase.gesture?.panBegan == true { context.fail(.unresolvedOnset, anchor: "top", sample: nil) }
        return
      }
      checkInteractionWindows(&context, chain: chain)
      judgeFingerLocked(&context, chain: chain, range: 0..<lift)
      let origin = FlingOnset.origin(samples: samples, lift: lift)
      let classes = FlingSampleClasses(
        samples: samples, chain: chain, from: origin, windows: context.windows, postChangeRule: judgesPostChangeWindows)
      let excused = classes.excused
      context.stalledSamples = classes.stalled
      context.unexcusedStalls = classes.unexcusedStalls
      context.postChangeSamples = classes.postChange.indices.filter { classes.postChange[$0] }
      // Every excused sample counts, whether or not the rest of the phase can be judged; so does every
      // sample the earlier rule excused (post-change samples it covered are judged now, but still count).
      let judged = samples.count - origin - 1
      let excusedCount = classes.calibrationExcluded[(origin + 1)...].filter { $0 }.count
      if Double(excusedCount) > FlingJudge.maximumExcusedFraction * Double(judged) {
        context.fail(.tooManyExcusedSamples(excused: excusedCount, judged: judged), anchor: "top", sample: nil)
      }
      let windows = context.windows
      let calibrated = DecayCalibration.calibrate(
        timestamps: samples[lift...].map(\.timestamp), positions: Array(chain.positions[lift...]),
        excused: Array(classes.calibrationExcluded[lift...]), changed: (lift..<samples.count).map { windows[$0] })
      guard let decay = context.phase.decayPerMillisecond ?? calibrated else {
        context.fail(.missingDecayFactor, anchor: "top", sample: nil)
        return
      }
      context.decayPerMillisecond = decay
      let frameMs = FlingJudge.medianInterval(timestamps: samples[lift...].map(\.timestamp)) * 1_000
      guard let start = resolveOnset(&context, chain: chain, lift: lift, classes: classes, decay: decay)
      else { return }
      var walker = FlingWalker(
        evaluator: self, decay: decay, excused: excused, earlierExcused: classes.calibrationExcluded,
        postChange: classes.postChange, cleanOnTime: classes.cleanOnTime, windows: windows, frameMs: frameMs)
      walker.start(start, samples: samples, incoming: incomingSteps(chain: chain, samples: samples))
      for index in (start.origin + 1)..<samples.count {
        walker.step(&context, index: index, chain: chain)
      }
      if let last = walker.lastDisplacement, abs(last) > stopThreshold {
        context.fail(.decelerationDidNotFinish, anchor: "top", sample: samples.count - 1)
      }
      if let stall = context.unexcusedStalls.first(where: Set(context.excusedSamples).contains) {
        context.fail(.postChangeStallExcused, anchor: "top", sample: stall)
      }
    }

    /// The incoming post's own step at each ordinary handoff the chain measured (not at a batch, not where the chain
    /// broke), where the post was seen once in the sample before: the chain takes the step from the post it hands
    /// over, so a move of the incoming post against it would reach neither the chain's per-frame check nor its fit.
    /// None when `judgesIncomingSteps` is off.
    func incomingSteps(chain: AnchorChain, samples: [ProbeSample]) -> [Int: Double] {
      var steps: [Int: Double] = [:]
      guard judgesIncomingSteps else { return steps }
      for index in chain.handoffs where !chain.batchHandoffs.contains(index) && !chain.startsSegment(index) {
        guard let anchor = samples[index].topAnchor, let after = anchor.minY,
          let before = samples[index - 1].uniqueRow(anchor.rowID)
        else { continue }
        steps[index] = after - before.minY
      }
      return steps
    }

  }
#endif
