import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Where the deceleration starts: sample, chain position, and initial velocity (points per millisecond).
  struct FlingOnset {
    let index: Int
    let y: Double
    let velocity: Double
    /// What UIKit's release left the first deceleration step short by, signed like `velocity`; zero unless
    /// the list shows a release (`DeviationEvaluator.releaseShortfall`).
    var release = 0.0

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
    /// A row's run of consecutive samples over the deceleration (`judgeWithinList`): how much the post's
    /// offset from it has changed since the run began, and the lowest and highest that change reached.
    fileprivate struct OffsetRun {
      var drift = 0.0
      var low = 0.0
      var high = 0.0

      func moved(by change: Double) -> OffsetRun {
        let drift = drift + change
        return OffsetRun(drift: drift, low: min(low, drift), high: max(high, drift))
      }
    }

    /// The deceleration starts at `origin` (`FlingOnset.origin`) from its finger-locked position with an
    /// initial velocity fitted with the start fixed at that sample's time, from the on-time samples of the
    /// first `FlingJudge.onsetSpan` seconds. Every on-time sample of that span must lie on the fitted
    /// trajectory, and with the origin lift sample it must be finger-locked too. With the start and its
    /// position fixed, a jump at the onset cannot be absorbed by the velocity (see `FlingJudge`). The start is
    /// not fitted, although UIKit may apply the release a few milliseconds into the first frame: a fitted start
    /// would absorb a shift of the whole list in that frame (the fault matrix's 1.5 pt shift at the first
    /// step). What such a release left the first step short by is credited to it only where the second step
    /// is judged per frame against it, and only within bounds (`releaseShortfall`). The post within the list
    /// is judged from the origin to the end of the phase (`judgeWithinList`).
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
      _ context: inout PhaseContext, chain: AnchorChain, lift: Int, classes: FlingSampleClasses, decay: Double
    ) -> FlingStart? {
      let excused = classes.excused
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
      guard let velocity = fitVelocity(&context, chain: chain, from: (origin, y), window: window, decay: decay) else {
        context.fail(.unresolvedOnset, anchor: "top", sample: lift)
        return nil
      }
      judgeWithinList(&context, chain: chain, from: origin, onsetThrough: span.last ?? origin)
      var onset = FlingOnset(index: origin, y: y, velocity: velocity)
      if creditsRelease {
        onset.release = releaseShortfall(context, chain: chain, classes: classes, onset: onset, decay: decay)
      }
      return .onset(onset)
    }

    /// The onset velocity fitted with the start fixed at `start` from the samples of `window`, each judged against
    /// the fitted trajectory; `nil` when the window gives no fit.
    private func fitVelocity(
      _ context: inout PhaseContext, chain: AnchorChain, from start: (index: Int, y: Double), window: [Int],
      decay: Double
    ) -> Double? {
      let samples = context.phase.samples
      let shape = { (index: Int) in
        FlingJudge.decayShape(
          elapsedMs: (samples[index].timestamp - samples[start.index].timestamp) * 1_000, decay: decay)
      }
      let y = start.y
      let numerator = window.reduce(0.0) { $0 + shape($1) * ((chain.positions[$1] ?? y) - y) }
      let denominator = window.reduce(0.0) { $0 + shape($1) * shape($1) }
      guard denominator > 0 else { return nil }
      let velocity = numerator / denominator
      context.onsetResidual = firstStepResidual(
        chain: chain, window: window, origin: start.index, fitted: { y + velocity * shape($0) }, velocity: velocity)
      for index in window {
        guard let position = chain.positions[index] else { continue }
        context.record(
          abs(position - (y + velocity * shape(index))), threshold: threshold, anchor: "top", sample: index)
      }
      return velocity
    }

    /// The post within the list, from the origin to the end of the phase. Outside a mutation window every row
    /// moves with the post (in every recorded fling, handoffs included, to the last bit). For each other row seen
    /// once in consecutive samples, the post's offset from it, accumulated step by step with its sign, must not
    /// change by more than the threshold between any two samples of that run: one row that keeps its place shows
    /// a jump of the post, however many rows moved with it, and a small move one way does not hide a larger one
    /// back. At a handoff the post's step is the incoming row's own (`postStep`), and the runs carry on: the chain
    /// measures that step on the outgoing row, which may be off screen, and the incoming row judged against that
    /// row alone left a jump of the new post against every other row unseen. The fit judges the list's motion;
    /// this judges the post within it, whatever UIKit's release did.
    ///
    /// A mutation window may move rows against the post (a batch that changes a height), so the runs start again
    /// after one, and after a step without a chain position or another row. Within the onset span (through `end`)
    /// there is no window (else the phase is already inconclusive), and a step without another row leaves the
    /// onset unresolved (inconclusive).
    private func judgeWithinList(
      _ context: inout PhaseContext, chain: AnchorChain, from origin: Int, onsetThrough end: Int
    ) {
      guard judgesOnsetAgainstRows else { return }
      let samples = context.phase.samples
      var runs: [TimelineRowID: OffsetRun] = [:]
      for index in (origin + 1)..<samples.count {
        guard !context.windows[index], let post = Self.postStep(chain: chain, samples: samples, at: index) else {
          // Within the span a missing position or a broken chain is already a failure or inconclusive.
          if index <= end { return }
          runs = [:]
          continue
        }
        let steps = Self.rowSteps(from: samples[index - 1], to: samples[index], excluding: post.row)
        guard !steps.isEmpty else {
          if index <= end {
            context.fail(.unresolvedOnset, anchor: "top", sample: index)
            return
          }
          runs = [:]
          continue
        }
        var next: [TimelineRowID: OffsetRun] = [:]
        var spread = 0.0
        for (row, step) in steps {
          let change = post.step - step
          let run = (runs[row] ?? OffsetRun()).moved(by: change)
          next[row] = run
          // Judged where the post moved against the row, so a run is reported once, not at every later sample.
          if abs(change) > FlingJudge.geometryNoise { spread = max(spread, run.high - run.low) }
        }
        runs = next
        context.record(spread, threshold: threshold, anchor: "top", sample: index)
      }
    }

    /// The post's step into `index` and the row that made it: at a handoff the incoming row's own step when it is
    /// seen once in both samples, else the chain's step (on the pinned row, or on a bridge rigid with it). `nil`
    /// without a chain step.
    static func postStep(
      chain: AnchorChain, samples: [ProbeSample], at index: Int
    ) -> (row: TimelineRowID?, step: Double)? {
      guard let now = chain.positions[index], let before = chain.positions[index - 1], !chain.startsSegment(index)
      else { return nil }
      let pinned = samples[index].topAnchor?.rowID
      if let pinned, pinned != samples[index - 1].topAnchor?.rowID, let after = samples[index].uniqueRow(pinned),
        let earlier = samples[index - 1].uniqueRow(pinned)
      {
        return (pinned, after.minY - earlier.minY)
      }
      return (pinned, now - before)
    }

    /// The step from `previous` to `sample` of every row seen once in both but `excluded`, in `sample`'s order.
    static func rowSteps(
      from previous: ProbeSample, to sample: ProbeSample, excluding excluded: TimelineRowID? = nil
    ) -> [(TimelineRowID, Double)] {
      var seen = Set<TimelineRowID>()
      return sample.rows.compactMap { row in
        guard row.rowID != excluded, seen.insert(row.rowID).inserted,
          let after = sample.uniqueRow(row.rowID), let before = previous.uniqueRow(row.rowID)
        else { return nil }
        return (row.rowID, after.minY - before.minY)
      }
    }

    /// What UIKit's release left the first deceleration step short by, signed like `velocity`, or zero.
    ///
    /// UIKit may apply the release a few milliseconds into the first deceleration frame: that step then falls
    /// short, every row with the post, and the steps after it decay as usual. Judged per frame against the
    /// short step, the second step would read the shortfall as a jump, so the shortfall is added to the first
    /// step where it is the second step's reference (`FlingWalker`). Credited only when the release explains
    /// the samples:
    /// - the origin and the four samples after it are steady (on time, no stall, no window), and every row seen
    ///   once in two consecutive of them, the outgoing and the incoming post of a handoff included, moved exactly as
    ///   the chain: a jump of the post alone or with some rows gets no credit;
    /// - the first step falls short of each of the next three steps decayed back to it, and those shortfalls
    ///   agree within `FlingJudge.releaseAgreement` (the steps after the first follow one decay, to a pixel): a
    ///   first step that is caught up in the second, or a jump of the list in a later step, gets none;
    /// - the least of them, the credit, is at least `FlingJudge.releaseMinimum` (pixel rounding of the steps
    ///   alone shows up to 0.2 pt in the recorded flings) and at most what `FlingJudge.releaseDelay` covers at
    ///   the fitted speed: a longer one is no release a few milliseconds late.
    /// The samples cannot tell such a release from a shift of the whole list against the fling in the first step
    /// by the same amount (decision 0001, known limits).
    func releaseShortfall(
      _ context: PhaseContext, chain: AnchorChain, classes: FlingSampleClasses, onset: FlingOnset, decay: Double
    ) -> Double {
      let samples = context.phase.samples
      let (origin, velocity, windows) = (onset.index, onset.velocity, context.windows)
      let steady = { (index: Int) in
        !classes.late[index] && !classes.stalled.contains(index) && !classes.postChange[index]
          && !classes.excused[index] && !windows[index]
      }
      let range = origin...(origin + FlingJudge.releaseSteps + 1)
      guard velocity != 0, range.upperBound < samples.count, chain.positions[origin] != nil,
        range.dropFirst().allSatisfy({ chain.positions[$0] != nil && !chain.startsSegment($0) && steady($0) })
      else { return 0 }
      let track = range.map { chain.positions[$0] ?? 0 }
      for index in range.dropFirst() {
        let step = track[index - origin] - track[index - origin - 1]
        let rows = Self.rowSteps(from: samples[index - 1], to: samples[index])
        if rows.contains(where: { abs($0.1 - step) > FlingJudge.geometryNoise }) { return 0 }
      }
      let direction = velocity < 0 ? -1.0 : 1.0
      let first = samples[origin + 1].timestamp
      let firstStep = (track[1] - track[0]) * direction
      let shortfalls = (2...(FlingJudge.releaseSteps + 1)).map { step in
        let elapsed = (samples[origin + step].timestamp - first) * 1_000
        return (track[step] - track[step - 1]) * direction * pow(decay, -elapsed) - firstStep
      }
      guard let low = shortfalls.min(), let high = shortfalls.max(),
        high - low <= FlingJudge.releaseAgreement + FlingJudge.geometryNoise, low >= FlingJudge.releaseMinimum,
        low <= abs(velocity) * FlingJudge.releaseDelay * 1_000
      else { return 0 }
      return low * direction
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
