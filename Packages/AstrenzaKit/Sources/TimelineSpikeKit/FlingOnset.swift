import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Where the deceleration starts: sample, chain position, and initial velocity (points per millisecond).
  struct FlingOnset {
    let index: Int
    let y: Double
    let velocity: Double

    /// Touch gap: a touch was skipped shortly before the lift, that is the finger stood still for a frame
    /// (moved less than `FlingJudge.stallMotion`) at sample `lift - 2` or `lift - 3` while touching from the
    /// sample before it through `lift - 1`, and caught up in the moves after it. A fling's finger moves
    /// several points per frame, so a still finger means a touch was not delivered in that frame; the scroll
    /// view then estimates its release velocity from a double move, not from the motion the probe saw.
    /// Measured: with the gap at `lift - 2` the first deceleration step came out 2 pt short of the steps
    /// after it (CI); with the gap at `lift - 3` it came out 1.1 pt short in one of 11 such home replay
    /// flings, while the other 10 and runs with the same finger record were normal (every other fling's
    /// second deceleration step was at most its first), so the release velocity varies from run to run. A
    /// skipped touch at `lift - 1`, in the lift sample, or at `lift - 4` or earlier did not affect the onset
    /// in the measured flings. Input only: the finger record and the touching flags; the anchor and the
    /// content are not consulted. The phase is inconclusive and only the start of its deceleration goes
    /// unjudged (`DeviationEvaluator.resolveOnset`).
    static func hasTouchGap(samples: [ProbeSample], before lift: Int) -> Bool {
      [2, 3].contains { offset in
        let gap = lift - offset
        guard gap >= 1, ((gap - 1)..<lift).allSatisfy({ samples[$0].touching }),
          let finger = samples[gap].fingerY, let previous = samples[gap - 1].fingerY
        else { return false }
        return abs(finger - previous) < FlingJudge.stallMotion - FlingJudge.reversalTolerance
      }
    }

    /// The deceleration's origin, from the independent finger record only (never from the anchor):
    /// - the finger moved into the lift sample (the touch-ended event carried a move): the list followed
    ///   that move and starts decelerating after it, so the origin is the lift sample, which must still be
    ///   finger-locked;
    /// - the finger did not move into the lift sample (moved less than `FlingJudge.stallMotion`): the list
    ///   applied its first deceleration step in the lift sample, so the origin is the previous sample (the
    ///   last finger-locked one) and the lift sample is judged on the trajectory.
    /// Measured on 180 recorded naive flings (CI and local): the lift sample was finger-locked in every
    /// fling whose finger moved into it, and carried a full deceleration step in every fling whose finger
    /// did not (7, apart from one stall at the lift).
    static func origin(samples: [ProbeSample], lift: Int) -> Int {
      guard lift >= 1, let now = samples[lift].fingerY, let before = samples[lift - 1].fingerY else { return lift }
      // A one-pixel move (1/3 pt on a 3x screen, with floating-point noise) is a move.
      return abs(now - before) < FlingJudge.stallMotion - FlingJudge.geometryNoise ? lift - 1 : lift
    }
  }

  /// How the deceleration model starts (`DeviationEvaluator.resolveOnset`).
  enum FlingStart {
    /// Seeded at the origin with the onset velocity fitted from the probe's samples.
    case onset(FlingOnset)
    /// A touch gap before the lift (`FlingOnset.hasTouchGap`): the first deceleration step (from the origin
    /// to the sample after it) and any sample before the seed are not judged, and the model seeds after the
    /// first step from the samples alone (`FlingWalker.startAfterFirstStep`).
    case afterFirstStep(origin: Int)

    var origin: Int {
      switch self {
      case .onset(let onset): onset.index
      case .afterFirstStep(let origin): origin
      }
    }
  }

  extension DeviationEvaluator {
    /// The deceleration starts at `origin` (`FlingOnset.origin`) from its finger-locked position with an
    /// initial velocity fitted with the start fixed at that sample's time, from the on-time samples of the
    /// first `FlingJudge.onsetSpan` seconds. Every on-time sample of that span must lie on the fitted
    /// trajectory, and with the origin lift sample it must be finger-locked too. With the start and its
    /// position fixed, a jump at the onset cannot be absorbed by the velocity (see `FlingJudge`). The fitted
    /// velocity, UIKit's own first deceleration frames, is the release speed the walk goes on from; the first
    /// step's displacement is not (`FlingWalker`). The start is not fitted, although UIKit may apply the release
    /// a few milliseconds into the first frame and leave a first step short of the fit: a fitted start would
    /// absorb a shift of the whole list in that frame (the fault matrix's 1.5 pt shift at the first step), which
    /// the samples cannot tell from a late release, so a short first step is judged on the fit like any sample.
    /// The post within the list is judged over the span too (`judgeAgainstRows`).
    ///
    /// The onset seeds the model, so it must be free of mutations: when a mutation window
    /// (`MutationWindows`) overlaps the lift sample or the samples from the origin through the onset span,
    /// the onset cannot be judged against an independent reference and the phase is inconclusive. Fewer
    /// than `FlingJudge.minimumOnsetSamples` on-time samples in the span is an unresolved onset
    /// (inconclusive).
    ///
    /// A touch gap before the lift (`FlingOnset.hasTouchGap`) makes the phase inconclusive (never a pass),
    /// and only the start of the deceleration goes unjudged: the scroll view's release velocity then does
    /// not come from the motion the probe saw, so no velocity fitted from that motion is a reference, and
    /// the measured effect was a short first deceleration step. The lift sample is still judged
    /// finger-locked when the finger moved into it, and the rest of the deceleration is judged frame to
    /// frame from a model seeded after the first step (`FlingStart.afterFirstStep`).
    func resolveOnset(
      _ context: inout PhaseContext, chain: AnchorChain, lift: Int, excused: [Bool], decay: Double
    ) -> FlingStart? {
      let samples = context.phase.samples
      let origin = FlingOnset.origin(samples: samples, lift: lift)
      guard let y = chain.positions[origin], chain.positions[lift] != nil, !chain.startsSegment(lift),
        !chain.startsSegment(origin), let offset = fingerOffset(chain: chain, samples: samples, before: lift)
      else {
        context.fail(.unresolvedOnset, anchor: "top", sample: lift)
        return nil
      }
      let touchGap = FlingOnset.hasTouchGap(samples: samples, before: lift)
      if touchGap { context.fail(.touchGapBeforeLift, anchor: "top", sample: lift) }
      if context.windows[lift] {
        context.fail(.mutationOverlaps(.liftSample), anchor: "top", sample: lift)
        return nil
      }
      if touchGap {
        judgeLiftSample(&context, chain: chain, lift: lift, origin: origin, offset: offset)
        return .afterFirstStep(origin: origin)
      }
      let start = samples[origin].timestamp
      let span = ((origin + 1)..<samples.count).filter { samples[$0].timestamp - start <= FlingJudge.onsetSpan }
      if context.windows.any(in: origin...(span.last ?? origin)) {
        let first = (origin...(span.last ?? origin)).first { context.windows[$0] }
        context.fail(.mutationOverlaps(.onset), anchor: "top", sample: first)
        return nil
      }
      judgeLiftSample(&context, chain: chain, lift: lift, origin: origin, offset: offset)
      let window = span.filter { !excused[$0] && chain.positions[$0] != nil }
      guard window.count >= FlingJudge.minimumOnsetSamples else {
        context.fail(.unresolvedOnset, anchor: "top", sample: lift)
        return nil
      }
      let shape = { (index: Int) in
        FlingJudge.decayShape(elapsedMs: (samples[index].timestamp - start) * 1_000, decay: decay)
      }
      let numerator = window.reduce(0.0) { $0 + shape($1) * ((chain.positions[$1] ?? y) - y) }
      let denominator = window.reduce(0.0) { $0 + shape($1) * shape($1) }
      guard denominator > 0 else {
        context.fail(.unresolvedOnset, anchor: "top", sample: lift)
        return nil
      }
      let velocity = numerator / denominator
      context.onsetResidual = firstStepResidual(
        chain: chain, window: window, origin: origin, fitted: { y + velocity * shape($0) }, velocity: velocity)
      for index in window {
        guard let position = chain.positions[index] else { continue }
        context.record(
          abs(position - (y + velocity * shape(index))), threshold: threshold, anchor: "top", sample: index)
      }
      judgeAgainstRows(&context, chain: chain, from: origin, through: span.last ?? origin)
      return .onset(FlingOnset(index: origin, y: y, velocity: velocity))
    }

    /// The post against the rows around it from the origin through the onset span: no mutation window lies
    /// there (else the phase is already inconclusive), so the list moves as one, and the post's travel since the
    /// origin must match its neighbour's within the threshold at every sample, on time or not. The fit judges
    /// the list's motion; this judges the post within the list, whatever UIKit's release did: a jump of the
    /// post alone that happens to cancel a short first step would otherwise look like a clean decay. A frame
    /// without a neighbour seen once in both samples leaves the onset unresolved (inconclusive).
    private func judgeAgainstRows(
      _ context: inout PhaseContext, chain: AnchorChain, from origin: Int, through end: Int
    ) {
      guard judgesOnsetAgainstRows, end > origin else { return }
      let samples = context.phase.samples
      var drift = 0.0
      for index in (origin + 1)...end {
        // A missing position or a broken chain is already a failure or inconclusive.
        guard let now = chain.positions[index], let before = chain.positions[index - 1], !chain.startsSegment(index)
        else { return }
        guard let neighbour = Self.neighbourStep(from: samples[index - 1], to: samples[index]) else {
          context.fail(.unresolvedOnset, anchor: "top", sample: index)
          return
        }
        drift += (now - before) - neighbour
        context.record(abs(drift), threshold: threshold, anchor: "top", sample: index)
      }
    }

    /// The step from `previous` to `sample` of the row nearest the top anchor that is seen once in both and is
    /// neither sample's top anchor (the first in `sample`'s order on a tie).
    static func neighbourStep(from previous: ProbeSample, to sample: ProbeSample) -> Double? {
      let anchors = [previous.topAnchor?.rowID, sample.topAnchor?.rowID]
      let anchorY = sample.topAnchor?.minY ?? previous.topAnchor?.minY ?? 0
      var best: (distance: Double, step: Double)?
      for row in sample.rows where !anchors.contains(row.rowID) {
        guard let after = sample.uniqueRow(row.rowID), let before = previous.uniqueRow(row.rowID) else { continue }
        let distance = abs(after.minY - anchorY)
        if best.map({ distance < $0.distance }) ?? true { best = (distance, after.minY - before.minY) }
      }
      return best?.step
    }

    /// The first deceleration sample's position against the fitted onset, in the fling's direction (negative: the
    /// first step fell short); `nil` unless that sample, the one after the origin, is in the fit. Recorded only.
    private func firstStepResidual(
      chain: AnchorChain, window: [Int], origin: Int, fitted: (Int) -> Double, velocity: Double
    ) -> Double? {
      guard let first = window.first, first == origin + 1, let position = chain.positions[first] else { return nil }
      return (position - fitted(first)) * (velocity < 0 ? -1 : 1)
    }

    /// With the origin at the lift sample the finger moved into it, and the list still follows it there.
    private func judgeLiftSample(
      _ context: inout PhaseContext, chain: AnchorChain, lift: Int, origin: Int, offset: Double
    ) {
      guard origin == lift, let liftY = chain.positions[lift], let finger = context.phase.samples[lift].fingerY
      else { return }
      context.record(abs(liftY - (finger + offset)), threshold: threshold, anchor: "top", sample: lift)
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
#endif
