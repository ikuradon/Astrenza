import Foundation

/// Fling: a real drag, the lift, and the deceleration after it, judged on the anchor chain
/// (`AnchorChain`, continuous across handoffs) against an exponential decay with factor `k` per
/// millisecond (calibrated per phase).
///
/// - Before the lift the content is finger-locked (`DeviationEvaluator.judgeFingerLocked`).
/// - Onset: the deceleration starts at the finger-locked lift sample. Its initial velocity is fitted
///   with that start fixed, from the on-time samples of the first `onsetSpan` seconds before any layout
///   change (when at least `minimumOnsetSamples` qualify), and every one of those samples is judged
///   against the fitted trajectory, so a jump at the onset cannot be absorbed into the model. A lift
///   sample that already moved on before the lift event is an unresolved onset (inconclusive), and so
///   is a skipped touch just before the lift (`FlingOnset.hasTouchGap`; the release velocity of the
///   scroll view then does not come from the motion the probe saw).
/// - Regular frames: `d_t` must match `d_{t-1} * k^dt` within the threshold.
/// - Hitch windows: an interval longer than `lateFactor` x the phase's median frame interval is late,
///   and a stall (observed motion below `stallMotion` while more than `stallPredictedMotion` was
///   predicted: the deceleration skipped a frame and advances twice in the next) is treated the same.
///   The late or stalled sample and the next `windowLength - 1` samples are excused from the per-frame
///   check. Each excused sample must lie inside the envelope between the last on-time position and the
///   decay trajectory extrapolated from it, widened by the threshold on both sides, and must not move
///   against the deceleration. The trajectory needs a valid motion estimate from judged on-time samples
///   before the window (the onset velocity, or `velocitySpan` of on-time history); without one the
///   window is unevaluable (inconclusive). The first on-time sample after the window is judged by its
///   position against that trajectory (in the stopping range against the envelope), and the model then
///   re-seeds.
/// - Every excused sample counts against `maximumExcusedFraction`. A height change on an excused sample
///   is not judged frame by frame: the phase is inconclusive (and the interaction repeated).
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

  /// Distance travelled after `elapsedMs` per unit initial velocity (points per ms) under the decay.
  static func decayShape(elapsedMs: Double, decay: Double) -> Double {
    guard elapsedMs > 0 else { return 0 }
    return decay < 1 ? (1 - pow(decay, elapsedMs)) / -log(decay) : elapsedMs
  }

  /// A stall: the observed per-frame motion is below this (points; a one-pixel step of exactly 1/3 pt on
  /// a 3x screen, give or take floating-point noise, is motion) ...
  static let stallMotion = 1.0 / 3
  /// ... while the predicted motion of that frame exceeds this (points).
  static let stallPredictedMotion = 0.5

  /// Excused samples of a fling from the lift on (`from`): each late sample by interval, and each stall
  /// (`stalled`), with the next `windowLength - 1` samples. A stall is treated like a late frame: the
  /// scroll view's deceleration skipped a frame and advances twice in the next. Windows chain.
  static func excusedSamples(samples: [ProbeSample], chain: AnchorChain, from lift: Int) -> [Bool] {
    var excused = Array(repeating: false, count: samples.count)
    let late = excusedSamples(timestamps: samples[lift...].map(\.timestamp))
    for (offset, isExcused) in late.enumerated() where isExcused { excused[lift + offset] = true }
    for index in stalledSamples(samples: samples, chain: chain, from: lift) {
      for window in index..<min(index + windowLength, samples.count) { excused[window] = true }
    }
    excused[lift] = false
    return excused
  }

  /// Stalls after the lift: samples whose observed chain motion is below `stallMotion` while the motion
  /// predicted for that frame exceeds `stallPredictedMotion`. The prediction extrapolates the mean
  /// velocity over the three intervals before (all with positions) through the nominal decay over the
  /// sample's own interval. Height changes do not exempt a sample: a height change on a stalled (excused)
  /// sample makes the phase inconclusive.
  static func stalledSamples(samples: [ProbeSample], chain: AnchorChain, from lift: Int) -> [Int] {
    var stalls: [Int] = []
    for index in (lift + 1)..<samples.count where index >= 4 {
      guard let now = chain.positions[index], let before = chain.positions[index - 1],
        !chain.startsSegment(index), abs(now - before) < stallMotion - reversalTolerance
      else { continue }
      var moved = 0.0
      var valid = true
      for earlier in (index - 3)..<index {
        guard let current = chain.positions[earlier], let previous = chain.positions[earlier - 1] else {
          valid = false
          break
        }
        moved += abs(current - previous)
      }
      let span = (samples[index - 1].timestamp - samples[index - 4].timestamp) * 1_000
      guard valid, span > 0 else { continue }
      let elapsed = (samples[index].timestamp - samples[index - 1].timestamp) * 1_000
      let predicted = moved / span * decayShape(elapsedMs: elapsed, decay: DecayCalibration.nominal)
      if predicted > stallPredictedMotion { stalls.append(index) }
    }
    return stalls
  }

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
    context.handoffs = chain.handoffs
    guard context.phase.gesture?.panBegan == true, let lift = context.phase.liftIndex, lift < samples.count, lift > 0
    else {
      // Not delivered to the list, or the lift was never seen inside the phase: judged as a drag only
      // (the content must not move without the gesture), never a pass.
      judgeFingerLocked(&context, chain: chain, range: samples.indices)
      if context.phase.gesture?.panBegan == true { context.fail(.unresolvedOnset, anchor: "top", sample: nil) }
      return
    }
    judgeFingerLocked(&context, chain: chain, range: 0..<lift)
    let excused = FlingJudge.excusedSamples(samples: samples, chain: chain, from: lift)
    context.stalledSamples = FlingJudge.stalledSamples(samples: samples, chain: chain, from: lift)
    // Every excused sample counts, whether or not the rest of the phase can be judged.
    let judged = samples.count - lift - 1
    let excusedCount = excused[(lift + 1)...].filter { $0 }.count
    if Double(excusedCount) > FlingJudge.maximumExcusedFraction * Double(judged) {
      context.fail(.tooManyExcusedSamples(excused: excusedCount, judged: judged), anchor: "top", sample: nil)
    }
    let calibrated = DecayCalibration.calibrate(
      timestamps: samples[lift...].map(\.timestamp), positions: Array(chain.positions[lift...]),
      excused: Array(excused[lift...]),
      changed: samples[lift...].map { $0.heightChangeApplied || !$0.changedRows.isEmpty })
    guard let decay = context.phase.decayPerMillisecond ?? calibrated else {
      context.fail(.missingDecayFactor, anchor: "top", sample: nil)
      return
    }
    context.decayPerMillisecond = decay
    let frameMs = FlingJudge.medianInterval(timestamps: samples[lift...].map(\.timestamp)) * 1_000
    guard let onset = resolveOnset(&context, chain: chain, lift: lift, excused: excused, decay: decay) else { return }
    var walker = FlingWalker(evaluator: self, decay: decay, excused: excused, frameMs: frameMs)
    walker.start(lift: onset.index, y: onset.y, time: samples[onset.index].timestamp, velocity: onset.velocity)
    for index in (onset.index + 1)..<samples.count {
      walker.step(&context, index: index, chain: chain)
    }
    if let last = walker.lastDisplacement, abs(last) > stopThreshold {
      context.fail(.decelerationDidNotFinish, anchor: "top", sample: samples.count - 1)
    }
  }

}

/// One chain position and its displacement since the previous sample.
private struct FlingPoint {
  let index: Int
  let time: Double
  let y: Double
  let displacement: Double
}

/// Walks the deceleration sample by sample (see `FlingJudge`).
private struct FlingWalker {
  let evaluator: DeviationEvaluator
  let decay: Double
  let excused: [Bool]
  let frameMs: Double
  var previous: (y: Double, time: Double)?
  var state: FlingState?
  /// Recent on-time points, for the trajectory velocity.
  var history: [FlingPoint] = []
  var lastDisplacement: Double?
  /// A height change landed on an unjudged sample since the last on-time state: the trajectory across it
  /// cannot separate the list's compensation from the hitch (the phase is already inconclusive).
  var unjudgedChange = false

  /// Seeds the model at the lift sample with the onset velocity (points per millisecond).
  mutating func start(lift: Int, y: Double, time: Double, velocity: Double) {
    state = FlingState(
      index: lift, y: y, time: time, velocity: velocity, displacement: velocity * frameMs, validVelocity: true)
    previous = (y, time)
  }

  mutating func step(_ context: inout PhaseContext, index: Int, chain: AnchorChain) {
    let sample = context.phase.samples[index]
    let changed = sample.heightChangeApplied || !sample.changedRows.isEmpty
    guard let y = chain.positions[index] else {
      previous = nil
      return
    }
    defer { previous = (y, sample.timestamp) }
    guard let last = previous, !chain.startsSegment(index) else {
      // Broken chain (already inconclusive): keep the velocity, re-base the position.
      rebase(y: y, time: sample.timestamp, index: index)
      if changed {
        context.fail(.heightChangeOnUnjudgedSample, anchor: "top", sample: index)
        unjudgedChange = true
      }
      return
    }
    let point = FlingPoint(index: index, time: sample.timestamp, y: y, displacement: y - last.y)
    lastDisplacement = point.displacement
    if excused[index] {
      if changed {
        context.fail(.heightChangeOnUnjudgedSample, anchor: "top", sample: index)
        unjudgedChange = true
      }
      judgeExcused(&context, point)
    } else if let state {
      judgeOnTime(&context, point, state: state, lastY: last.y, interval: (point.time - last.time) * 1_000)
    }
  }

  private mutating func rebase(y: Double, time: Double, index: Int) {
    history = []
    guard let state else { return }
    let elapsed = (time - state.time) * 1_000
    self.state = FlingState(
      index: index, y: y, time: time, velocity: state.velocity * pow(decay, elapsed),
      displacement: state.displacement * pow(decay, elapsed), validVelocity: false)
  }

  /// Regular frame: per-frame decay; the first frame after the lift and the first sample after a hitch
  /// window: position on the trajectory.
  private mutating func judgeOnTime(
    _ context: inout PhaseContext, _ point: FlingPoint, state: FlingState, lastY: Double, interval: Double
  ) {
    let predictedY: Double
    let onset = state.index == point.index - 1 && history.isEmpty
    if state.index == point.index - 1 && !onset {
      predictedY = lastY + state.displacement * pow(decay, interval)
      // Killed momentum is judged on the smoothed velocity: a single pixel-aligned displacement can read
      // 0.67 pt for a true 0.4 pt per frame, and the next frame then legitimately shows no movement.
      let expected = state.velocity * interval * pow(decay, interval)
      if abs(expected) > evaluator.killThreshold && abs(point.displacement) < 0.05 {
        context.fail(.momentumKilled, anchor: "top", sample: point.index)
      }
    } else {
      if unjudgedChange {
        // The exit of a hitch window that holds an unjudged height change: not judged against the
        // trajectory across that change; the model re-seeds here (the phase is inconclusive and repeated).
        unjudgedChange = false
        self.state = onTimeState(point, interval: interval)
        return
      }
      predictedY = state.trajectory(at: point.time, decay: decay)
      if !onset && abs(state.velocity) * frameMs < evaluator.killThreshold {
        // Stopping range (where the per-frame check allows a stop): the list may have stopped anywhere
        // along the trajectory during the hitch.
        judgeEnvelope(&context, point, from: state.y, to: predictedY, direction: state.velocity)
        self.state = onTimeState(point, interval: interval)
        return
      }
    }
    context.record(abs(point.y - predictedY), threshold: evaluator.threshold, anchor: "top", sample: point.index)
    self.state = onTimeState(point, interval: interval)
  }

  /// State at an on-time point. The velocity comes from the on-time history over `velocitySpan` when
  /// available (exponential decay integrated back), otherwise from the last interval (not valid for an
  /// envelope).
  private mutating func onTimeState(_ point: FlingPoint, interval: Double) -> FlingState {
    history.removeAll { point.time - $0.time > FlingJudge.velocitySpanLimit }
    var state = FlingState(
      index: point.index, y: point.y, time: point.time, velocity: point.displacement / max(interval, 1e-9),
      displacement: point.displacement, validVelocity: false)
    if let earlier = history.last(where: { point.time - $0.time >= FlingJudge.velocitySpan - 1e-6 }) {
      let span = (point.time - earlier.time) * 1_000
      let moved = point.y - earlier.y
      state.velocity = decay < 1 ? moved * -log(decay) / (pow(decay, -span) - 1) : moved / span
      state.validVelocity = true
    } else if let current = self.state, current.validVelocity {
      // Until the history spans `velocitySpan`: the onset velocity (decayed) is still the estimate.
      state.velocity = current.velocity * pow(decay, (point.time - current.time) * 1_000)
      state.validVelocity = true
    }
    history.append(point)
    return state
  }

  private mutating func judgeExcused(_ context: inout PhaseContext, _ point: FlingPoint) {
    context.excusedSamples.append(point.index)
    guard let state, state.validVelocity else {
      context.fail(.unevaluableHitchWindow, anchor: "top", sample: point.index)
      return
    }
    judgeEnvelope(
      &context, point, from: state.y, to: state.trajectory(at: point.time, decay: decay), direction: state.velocity)
  }

  /// The point must lie between `from` and `to` widened by the threshold, without moving against
  /// `direction`.
  private func judgeEnvelope(
    _ context: inout PhaseContext, _ point: FlingPoint, from: Double, to: Double, direction: Double
  ) {
    let low = min(from, to)
    let high = max(from, to)
    context.maxEnvelopeWidth = max(context.maxEnvelopeWidth, high - low + 2 * evaluator.threshold)
    let outside = max(0, low - point.y, point.y - high)
    context.record(outside, threshold: evaluator.threshold, anchor: "top", sample: point.index)
    if direction != 0 && point.displacement * (direction > 0 ? 1 : -1) < -FlingJudge.reversalTolerance {
      context.fail(.motionReversed, anchor: "top", sample: point.index)
    }
  }
}
