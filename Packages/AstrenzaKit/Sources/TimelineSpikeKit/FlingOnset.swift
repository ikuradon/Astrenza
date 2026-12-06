import Foundation

/// Where the deceleration starts: sample, chain position, and initial velocity (points per millisecond).
struct FlingOnset {
  let index: Int
  let y: Double
  let velocity: Double

  /// Touch gap: the last finger move before the lift sample (into sample `lift - 1`) was a catch-up
  /// after a skipped touch, that is the finger stood still for a frame (moved less than
  /// `FlingJudge.stallMotion`) at sample `lift - 2` while touching. A fling's finger moves several points
  /// per frame, so a still finger means a touch was not delivered in that frame; the scroll view then
  /// estimates its release velocity from a double move (measured on CI: the first deceleration step came
  /// out 2 pt short of the steps after it). Input only: the anchor is not consulted. A skipped touch
  /// earlier, or one in the lift sample itself, did not affect the onset in the measured flings (152
  /// flings: offsets -1 to -5 equally frequent, failures only at -2).
  static func hasTouchGap(samples: [ProbeSample], before lift: Int) -> Bool {
    let gap = lift - 2
    guard gap >= 1, samples[gap - 1].touching, samples[gap].touching, samples[lift - 1].touching,
      let finger = samples[gap].fingerY, let previous = samples[gap - 1].fingerY
    else { return false }
    return abs(finger - previous) < FlingJudge.stallMotion - FlingJudge.reversalTolerance
  }
}

extension DeviationEvaluator {
  /// The deceleration starts at the lift sample from the finger-locked position (the list follows the
  /// finger until the lift; `judgeFingerLocked` holds `anchor - finger` constant) with an initial velocity
  /// fitted with the start fixed at that sample's time. The fit uses the on-time samples of the first
  /// `FlingJudge.onsetSpan` seconds, before the first height change when at least
  /// `FlingJudge.minimumOnsetSamples` qualify (then the velocity is independent of the mutation), and
  /// every on-time sample of that span must lie on the fitted trajectory. With the start and its position
  /// fixed, a jump at the onset cannot be absorbed by the velocity (see `FlingJudge`).
  ///
  /// The start is the lift sample when it is still finger-locked. When it is not, the finger lifted
  /// between the previous UI update and the lift sample, and the list applied its first deceleration
  /// step in the lift sample (measured: the lift event 12 ms before that update). The start is then the
  /// previous sample, finger-locked by the drag judge, and the lift sample is judged against the fitted
  /// trajectory like every onset sample, so a jump on it still fails. When the lift event preceded the
  /// previous update, no sample is known to be finger-locked at the start: the onset is unresolved
  /// (inconclusive).
  func resolveOnset(
    _ context: inout PhaseContext, chain: AnchorChain, lift: Int, excused: [Bool], decay: Double
  ) -> FlingOnset? {
    let samples = context.phase.samples
    guard let liftY = chain.positions[lift], !chain.startsSegment(lift), let finger = samples[lift].fingerY,
      let offset = fingerOffset(chain: chain, samples: samples, before: lift)
    else {
      context.fail(.unresolvedOnset, anchor: "top", sample: lift)
      return nil
    }
    if FlingOnset.hasTouchGap(samples: samples, before: lift) {
      context.fail(.touchGapBeforeLift, anchor: "top", sample: lift)
      return nil
    }
    var origin = lift
    if abs(liftY - (finger + offset)) > threshold {
      let liftTime = context.phase.gesture?.liftTime ?? samples[lift].timestamp
      guard liftTime >= samples[lift - 1].timestamp, chain.positions[lift - 1] != nil else {
        context.fail(.unresolvedOnset, anchor: "top", sample: lift)
        return nil
      }
      origin = lift - 1
    }
    guard let y = chain.positions[origin] else { return nil }
    let start = samples[origin].timestamp
    let window = ((origin + 1)..<samples.count).filter { index in
      !excused[index] && chain.positions[index] != nil && samples[index].timestamp - start <= FlingJudge.onsetSpan
    }
    let firstChange = window.first { samples[$0].heightChangeApplied || !samples[$0].changedRows.isEmpty }
    let clean = window.filter { index in firstChange.map { index < $0 } ?? true }
    let fitted = clean.count >= FlingJudge.minimumOnsetSamples ? clean : window
    guard fitted.count >= FlingJudge.minimumOnsetSamples else {
      context.fail(.unresolvedOnset, anchor: "top", sample: lift)
      return nil
    }
    let shape = { (index: Int) in
      FlingJudge.decayShape(elapsedMs: (samples[index].timestamp - start) * 1_000, decay: decay)
    }
    let numerator = fitted.reduce(0.0) { $0 + shape($1) * ((chain.positions[$1] ?? y) - y) }
    let denominator = fitted.reduce(0.0) { $0 + shape($1) * shape($1) }
    guard denominator > 0 else {
      context.fail(.unresolvedOnset, anchor: "top", sample: lift)
      return nil
    }
    let velocity = numerator / denominator
    for index in window {
      guard let position = chain.positions[index] else { continue }
      context.record(abs(position - (y + velocity * shape(index))), threshold: threshold, anchor: "top", sample: index)
    }
    return FlingOnset(index: origin, y: y, velocity: velocity)
  }

  /// `anchor - finger` once the content follows the finger (the last finger-locked sample before `index`).
  private func fingerOffset(chain: AnchorChain, samples: [ProbeSample], before index: Int) -> Double? {
    guard let start = chain.positions[0] else { return nil }
    for candidate in stride(from: index - 1, through: 0, by: -1) {
      guard let position = chain.positions[candidate], let finger = samples[candidate].fingerY else { continue }
      if abs(position - start) > FingerLock.stillTolerance || chain.startsSegment(candidate) {
        return position - finger
      }
    }
    return nil
  }
}
