import Foundation

/// Fling (deceleration after a real lift) judged against an exponential decay with factor `k` per
/// millisecond (calibrated per phase).
///
/// - Sample 0 is taken at the lift. The interval that follows can still carry the last finger movement
///   (the lift is delivered before the commit with that movement), so it never seeds the model.
/// - Regular frames: `d_t` must match `d_{t-1} * k^dt` within the threshold.
/// - Hitch windows: an interval longer than `lateFactor` x the phase's median frame interval is late. A
///   scroll view then lags at the late frame and catches up over the next frames, so the late sample and
///   the next `windowLength - 1` samples are excused from the per-frame check. Each excused sample must
///   lie inside the envelope between the last on-time position and the decay trajectory extrapolated
///   from it, widened by the threshold on both sides, and must not move against the deceleration. The
///   first sample after the window is judged by its position against that trajectory, and the model
///   then re-seeds. More than `maximumExcusedFraction` excused samples fails the phase.
enum FlingJudge {
  static let lateFactor = 1.5
  static let windowLength = 3
  static let maximumExcusedFraction = 0.2
  /// Movement against the deceleration below this counts as none (positions are pixel aligned).
  static let reversalTolerance = 0.01

  /// Which samples are excused: a late sample and the `windowLength - 1` samples after it. Sample 0
  /// (the lift) has no interval and is never excused.
  static func excusedSamples(timestamps: [Double]) -> [Bool] {
    guard timestamps.count > 2 else { return Array(repeating: false, count: timestamps.count) }
    let intervals = zip(timestamps.dropFirst(), timestamps).map { $0 - $1 }
    let median = intervals.sorted()[intervals.count / 2]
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

  /// Position on the decay trajectory at `time` (exponential velocity decay with `decay` per ms).
  func trajectory(at time: Double, decay: Double) -> Double {
    let elapsed = (time - self.time) * 1_000
    guard decay < 1 else { return y + velocity * elapsed }
    return y + velocity * (1 - pow(decay, elapsed)) / -log(decay)
  }
}

extension DeviationEvaluator {
  func evaluateFling(_ context: inout PhaseContext) {
    guard let decay = context.phase.decayPerMillisecond else {
      context.fail(.missingDecayFactor, anchor: "top", sample: nil)
      return
    }
    let samples = context.phase.samples
    var walker = FlingWalker(
      evaluator: self, decay: decay, excused: FlingJudge.excusedSamples(timestamps: samples.map(\.timestamp)))
    for (index, sample) in samples.enumerated() {
      guard walker.step(&context, index: index, sample: sample) else { return }
    }
    if let last = walker.lastDisplacement, abs(last) > stopThreshold {
      context.fail(.decelerationDidNotFinish, anchor: "top", sample: samples.count - 1)
    }
    let judged = samples.count - 1
    if Double(context.excusedSamples.count) > FlingJudge.maximumExcusedFraction * Double(judged) {
      context.fail(
        .tooManyExcusedSamples(excused: context.excusedSamples.count, judged: judged), anchor: "top", sample: nil)
    }
  }
}

/// One observed position of the pinned anchor and its displacement since the previous sample.
private struct FlingPoint {
  let index: Int
  let time: Double
  let y: Double
  let displacement: Double
}

/// Walks a fling phase sample by sample (see `FlingJudge`).
private struct FlingWalker {
  let evaluator: DeviationEvaluator
  let decay: Double
  let excused: [Bool]
  var pinned: TimelineRowID?
  var height = 0.0
  /// First usable position (the lift sample, or the first sample after an early re-pick).
  var origin: Double?
  var previous: (y: Double, time: Double)?
  var state: FlingState?
  /// Excused samples before the model was seeded, judged once it is.
  var pending: [FlingPoint] = []
  var lastDisplacement: Double?
  /// The pinned anchor was re-picked: the next position of the new anchor becomes the base.
  var rebase = false

  /// Returns `false` when evaluation of the phase must stop.
  mutating func step(_ context: inout PhaseContext, index: Int, sample: ProbeSample) -> Bool {
    guard let observation = sample.topAnchor else {
      context.fail(.missingAnchor, anchor: "top", sample: index)
      return true
    }
    if let pinnedID = pinned, pinnedID != observation.rowID {
      guard repick(context.phase.viewport, time: sample.timestamp) else {
        context.fail(.illegalRepick, anchor: "top", sample: index)
        return false
      }
    }
    pinned = observation.rowID
    guard let minY = evaluator.present(observation, &context, label: "top", sample: index) else { return true }
    height = observation.height
    defer { previous = (minY, sample.timestamp) }
    guard let last = previous, !rebase else {
      startBase(index: index, time: sample.timestamp, y: minY)
      return true
    }
    let point = FlingPoint(index: index, time: sample.timestamp, y: minY, displacement: minY - last.y)
    lastDisplacement = point.displacement
    if index < excused.count && excused[index] {
      judgeExcused(&context, point)
    } else if let state {
      judgeOnTime(&context, point, state: state, lastY: last.y, interval: (point.time - last.time) * 1_000)
    } else if index >= 2 {
      seed(&context, point, interval: (point.time - last.time) * 1_000)
    }
    return true
  }

  /// First position of the phase or of a re-picked anchor.
  private mutating func startBase(index: Int, time: Double, y: Double) {
    rebase = false
    if state != nil {
      state?.y = y
      state?.time = time
      state?.index = index
    } else {
      origin = y
    }
  }

  /// Regular frame: per-frame decay; first sample after a hitch window: position on the trajectory.
  private mutating func judgeOnTime(
    _ context: inout PhaseContext, _ point: FlingPoint, state: FlingState, lastY: Double, interval: Double
  ) {
    let predictedY: Double
    if state.index == point.index - 1 {
      let predicted = state.displacement * pow(decay, interval)
      predictedY = lastY + predicted
      if abs(predicted) > evaluator.killThreshold && abs(point.displacement) < 0.05 {
        context.fail(.momentumKilled, anchor: "top", sample: point.index)
      }
    } else {
      predictedY = state.trajectory(at: point.time, decay: decay)
    }
    evaluator.checkScrollingPosition(
      &context, observedY: point.y, predictedY: predictedY, height: height, sample: point.index)
    self.state = FlingState(point, interval: interval)
  }

  /// The first on-time interval after the lift seeds the model; excused samples before it are judged
  /// against the envelope between the origin and this sample.
  private mutating func seed(_ context: inout PhaseContext, _ point: FlingPoint, interval: Double) {
    state = FlingState(point, interval: interval)
    if let origin {
      for item in pending {
        judgeEnvelope(&context, item, from: origin, to: point.y, direction: point.displacement)
      }
    }
    pending = []
  }

  private mutating func judgeExcused(_ context: inout PhaseContext, _ point: FlingPoint) {
    context.excusedSamples.append(point.index)
    guard let state else {
      pending.append(point)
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

  /// The pinned anchor changed. Allowed only once its predicted position has left the viewport; the
  /// velocity (shared by all rows) carries over to the new anchor, whose position becomes the base.
  private mutating func repick(_ viewport: ProbeViewport, time: Double) -> Bool {
    if let state {
      let predictedY = state.trajectory(at: time, decay: decay)
      if viewport.isVisible(minY: predictedY, height: height) { return false }
      let elapsed = (time - state.time) * 1_000
      self.state?.velocity = state.velocity * pow(decay, elapsed)
      self.state?.displacement = state.displacement * pow(decay, elapsed)
    } else {
      pending = []
    }
    rebase = true
    return true
  }
}

extension FlingState {
  fileprivate init(_ point: FlingPoint, interval: Double) {
    self.init(
      index: point.index, y: point.y, time: point.time, velocity: point.displacement / max(interval, 1e-9),
      displacement: point.displacement)
  }
}
