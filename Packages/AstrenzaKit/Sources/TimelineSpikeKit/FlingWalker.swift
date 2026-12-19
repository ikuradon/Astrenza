import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// One chain position and its displacement since the previous sample.
  struct FlingPoint {
    let index: Int
    let time: Double
    let y: Double
    let displacement: Double
  }

  /// Walks the deceleration sample by sample (see `FlingJudge`).
  struct FlingWalker {
    let evaluator: DeviationEvaluator
    let decay: Double
    let excused: [Bool]
    /// Samples the earlier rule (before post-change windows) excused: outside post-change windows, a mutation
    /// window over one of them, or over the first sample after them, stays inconclusive as before.
    let earlierExcused: [Bool]
    /// Samples in a post-change window, and clean on-time samples (`FlingSampleClasses`).
    let postChange: [Bool]
    let cleanOnTime: [Bool]
    let windows: MutationWindows
    let frameMs: Double
    var previous: (y: Double, time: Double)?
    /// The previous sample was excused (by either rule): this one is a hitch window's exit.
    var afterExcused = false
    var state: FlingState?
    /// Recent on-time points (never mutation-affected), for the trajectory velocity.
    var history: [FlingPoint] = []
    var lastDisplacement: Double?
    /// A mutation window overlapped a sample that cannot be judged (the phase is already inconclusive):
    /// nothing is judged until the first clean on-time sample, which re-seeds the model unjudged.
    var suspended = false

    /// After a touch gap the model is not seeded yet, and no sample is judged (`startAfterFirstStep`).
    var awaitingSeed = false
    /// The model was seeded after a touch gap and its velocity is not valid yet (`startAfterFirstStep`).
    var seededWithoutVelocity = false
    /// What UIKit's release left the first deceleration step short by, signed like the velocity
    /// (`FlingOnset.release`), and the sample of that step, the one after the origin: added to that step where it is
    /// the second step's per-frame reference, once. A later step judged like an onset (after a broken chain re-bases
    /// the model) never gets it.
    var release: (sample: Int, points: Double)?
    /// At an ordinary handoff on time, the incoming post's own step (`incomingSteps`): the chain measures the step on
    /// the post it hands over, so the incoming post is judged too, against the same reference as the chain.
    var incomingSteps: [Int: Double] = [:]

    mutating func start(_ start: FlingStart, samples: [ProbeSample], incoming: [Int: Double] = [:]) {
      incomingSteps = incoming
      switch start {
      case .onset(let onset):
        self.start(lift: onset.index, y: onset.y, time: samples[onset.index].timestamp, velocity: onset.velocity)
        release = onset.release == 0 ? nil : (onset.index + 1, onset.release)
      case .afterFirstStep:
        startAfterFirstStep()
      }
    }

    /// Seeds the model at the origin with the onset velocity (points per millisecond).
    mutating func start(lift: Int, y: Double, time: Double, velocity: Double) {
      state = FlingState(
        index: lift, y: y, time: time, velocity: velocity, displacement: velocity * frameMs, validVelocity: true)
      previous = (y, time)
    }

    /// After a touch gap before the lift: the walk starts at the sample after the origin with no previous
    /// position, so the first deceleration step is not judged, and the model seeds at the first later sample
    /// that is clean and on time, as is the sample before it (`isSeedable`): normally the second step. Both
    /// ends of the seed's step are clean and on time, so it is one frame, and the next on-time sample is
    /// judged per frame against it (a jump in the second step fails there). The seed's velocity is that one
    /// step and nothing earlier backs it: unlike the re-seed after an unjudgeable mutation window, which keeps
    /// the earlier valid velocity, it is not valid until the on-time history spans `FlingJudge.velocitySpan`.
    /// Until then a late frame's or a stall's window exit is not judged against its trajectory
    /// (`judgeOnTime`) and re-seeds it. Unjudged, then: the first step, the exit of a late frame or a stall
    /// before the velocity is valid, and the samples before the seed when a late frame, stall, mutation
    /// window or handoff right after the first step delays it; none of them is counted as excused.
    mutating func startAfterFirstStep() {
      state = nil
      previous = nil
      awaitingSeed = true
    }

    /// Clean and on time in both rules (not excused, not mutation-affected, outside post-change windows),
    /// in the chain segment of the sample before it.
    private func isSeedable(_ index: Int, chain: AnchorChain) -> Bool {
      index > 0 && chain.positions[index] != nil && chain.positions[index - 1] != nil && !chain.startsSegment(index)
        && !excused[index] && !earlierExcused[index] && !windows[index] && !postChange[index]
    }

    /// While the model waits for its seed after a touch gap: records the position, judges nothing, and seeds
    /// at the first seedable sample whose previous sample is seedable too. Returns whether the sample was
    /// handled here.
    private mutating func awaitSeed(index: Int, chain: AnchorChain, time: Double) -> Bool {
      guard awaitingSeed else { return false }
      guard let y = chain.positions[index] else {
        previous = nil
        return true
      }
      defer {
        previous = (y, time)
        afterExcused = excused[index] || earlierExcused[index]
      }
      guard let last = previous else { return true }
      lastDisplacement = y - last.y
      if isSeedable(index, chain: chain) && isSeedable(index - 1, chain: chain) {
        awaitingSeed = false
        seededWithoutVelocity = true
        let point = FlingPoint(index: index, time: time, y: y, displacement: y - last.y)
        state = onTimeState(point, interval: (time - last.time) * 1_000, perFrame: true)
      }
      return true
    }

    mutating func step(_ context: inout PhaseContext, index: Int, chain: AnchorChain) {
      let sample = context.phase.samples[index]
      if awaitSeed(index: index, chain: chain, time: sample.timestamp) { return }
      let affected = windows[index]
      guard let y = chain.positions[index] else {
        previous = nil
        return
      }
      let exit = afterExcused
      defer {
        previous = (y, sample.timestamp)
        afterExcused = excused[index] || earlierExcused[index]
      }
      guard let last = previous, !chain.startsSegment(index) else {
        // Broken chain (already inconclusive): keep the velocity, re-base the position.
        rebase(y: y, time: sample.timestamp, index: index)
        if affected { suspended = true }
        return
      }
      let point = FlingPoint(index: index, time: sample.timestamp, y: y, displacement: y - last.y)
      lastDisplacement = point.displacement
      if earlierExcused[index] && !excused[index], let state {
        // The earlier rule checked this sample in the envelope, which forbids moving against the deceleration.
        checkReversal(&context, point, direction: state.velocity)
      }
      if postChange[index] {
        judgePostChange(&context, point, lastY: last.y, interval: (point.time - last.time) * 1_000)
      } else {
        judgeOutsidePostChange(&context, point, lastY: last.y, interval: (point.time - last.time) * 1_000, exit: exit)
      }
    }

    /// A sample outside every post-change window: excused in a hitch window, mutation-affected, or on time.
    private mutating func judgeOutsidePostChange(
      _ context: inout PhaseContext, _ point: FlingPoint, lastY: Double, interval: Double, exit: Bool
    ) {
      let index = point.index
      let affected = windows[index]
      if excused[index] {
        if affected {
          context.fail(.mutationOverlaps(.hitchWindow), anchor: "top", sample: index)
          suspended = true
        }
        judgeExcused(&context, point)
        return
      }
      guard let state else { return }
      if affected && earlierExcused[index] {
        // Excused before the post-change rule, now judged on time: the mutation window keeps it inconclusive.
        context.fail(.mutationOverlaps(.hitchWindow), anchor: "top", sample: index)
        suspended = true
      }
      if affected && exit {
        // The exit of a hitch window in a mutation window: neither reference is independent.
        context.fail(.mutationOverlaps(.windowExit), anchor: "top", sample: index)
        suspended = true
      }
      if suspended {
        if !affected {
          suspended = false
          self.state = onTimeState(point, interval: interval, perFrame: false)
        }
        return
      }
      if affected {
        judgeMutationSample(&context, point, state: state)
        return
      }
      judgeOnTime(&context, point, state: state, lastY: lastY, interval: interval)
    }

    /// A sample in a post-change window (`FlingSampleClasses`), never excused. A clean on-time sample is
    /// judged as usual (per frame, or on the trajectory after disturbed samples) and updates the model. Any
    /// other (late, stalled, mutation-affected, or after an unjudgeable window) is judged on the trajectory
    /// of the last clean state at its own timestamp, and does not update it: every disturbed sample of the
    /// window, and the clean sample after them, is judged against the same independent reference; more than
    /// the threshold off fails.
    /// A mutation-affected sample here, late or excused by the earlier rule or the exit of such a window, is
    /// not inconclusive: the last clean state's trajectory is an independent reference, so it is judged
    /// strictly against it. Without one (no valid velocity, a broken chain) or off it while stopping
    /// (`ambiguousStop`) it stays inconclusive.
    private mutating func judgePostChange(
      _ context: inout PhaseContext, _ point: FlingPoint, lastY: Double, interval: Double
    ) {
      guard let state else { return }
      let clean = cleanOnTime[point.index]
      if clean && !suspended {
        judgeOnTime(&context, point, state: state, lastY: lastY, interval: interval)
        return
      }
      guard state.validVelocity else {
        context.fail(.mutationOverlaps(.noVelocity), anchor: "top", sample: point.index)
        return
      }
      judgeTrajectory(&context, point, state: state)
      if clean {
        // After an unjudgeable window the first clean on-time sample re-seeds the model once judged.
        suspended = false
        self.state = onTimeState(point, interval: interval, perFrame: false)
      }
    }

    /// A mutation-affected on-time sample: judged against the trajectory of the last clean state, which it
    /// does not update (see `FlingJudge`).
    private func judgeMutationSample(_ context: inout PhaseContext, _ point: FlingPoint, state: FlingState) {
      guard state.validVelocity else {
        context.fail(.mutationOverlaps(.noVelocity), anchor: "top", sample: point.index)
        return
      }
      judgeTrajectory(&context, point, state: state)
    }

    /// Position against the trajectory of `state`. Off it in the stopping range but inside the envelope (the
    /// list may have stopped there) is ambiguous: inconclusive.
    private func judgeTrajectory(_ context: inout PhaseContext, _ point: FlingPoint, state: FlingState) {
      let predicted = state.trajectory(at: point.time, decay: decay)
      let deviation = abs(point.y - predicted)
      let stopping = abs(state.velocity) * frameMs < evaluator.killThreshold
      if deviation > evaluator.threshold && stopping {
        let low = min(state.y, predicted) - evaluator.threshold
        let high = max(state.y, predicted) + evaluator.threshold
        let reversed =
          state.velocity != 0 && point.displacement * (state.velocity > 0 ? 1 : -1) < -FlingJudge.reversalTolerance
        if point.y >= low && point.y <= high && !reversed {
          context.fail(.ambiguousStop, anchor: "top", sample: point.index)
          return
        }
      }
      context.record(deviation, threshold: evaluator.threshold, anchor: "top", sample: point.index)
    }

    private mutating func rebase(y: Double, time: Double, index: Int) {
      history = []
      guard let state else { return }
      let elapsed = (time - state.time) * 1_000
      self.state = FlingState(
        index: index, y: y, time: time, velocity: state.velocity * pow(decay, elapsed),
        displacement: state.displacement * pow(decay, elapsed), validVelocity: false, perFrame: false)
    }

    /// Regular frame: per-frame decay. The first frame after the origin, and the first sample after a hitch
    /// or mutation window (or after a re-seed): position on the trajectory. The first step is the second
    /// step's reference with what the release left it short by (`FlingOnset.release`, none unless the whole
    /// list shows a release), at the step after the origin only and once; a re-based onset gets none. At a
    /// handoff the incoming post is judged against the same reference as the chain (`judgeIncoming`).
    private mutating func judgeOnTime(
      _ context: inout PhaseContext, _ point: FlingPoint, state: FlingState, lastY: Double, interval: Double
    ) {
      let onset = state.index == point.index - 1 && history.isEmpty
      guard state.index == point.index - 1 && !onset && state.perFrame else {
        if onset {
          let reference = state.trajectory(at: point.time, decay: decay)
          context.record(abs(point.y - reference), threshold: evaluator.threshold, anchor: "top", sample: point.index)
          judgeIncoming(&context, point, lastY: lastY, reference: reference)
        } else if seededWithoutVelocity && !state.validVelocity {
          // Seeded after a touch gap from one pixel-aligned step: its trajectory is no reference (rounding
          // alone moves it by more than the threshold within a few frames at fling speeds). Not judged; the
          // model re-seeds here.
        } else {
          // The exit of a hitch or mutation window: against the trajectory at every speed. Its displacement
          // spans the window, so the next sample is judged on the trajectory too.
          judgeTrajectory(&context, point, state: state)
          judgeIncoming(&context, point, lastY: lastY, reference: state.trajectory(at: point.time, decay: decay))
        }
        var next = onTimeState(point, interval: interval, perFrame: onset || state.index == point.index - 1)
        if onset, let release, release.sample == point.index { next.displacement += release.points }
        if onset { release = nil }
        self.state = next
        return
      }
      let predictedY = lastY + state.displacement * pow(decay, interval)
      // Killed momentum is judged on the smoothed velocity: a single pixel-aligned displacement can read
      // 0.67 pt for a true 0.4 pt per frame, and the next frame then legitimately shows no movement.
      let expected = state.velocity * interval * pow(decay, interval)
      if abs(expected) > evaluator.killThreshold && abs(point.displacement) < 0.05 {
        context.fail(.momentumKilled, anchor: "top", sample: point.index)
      }
      context.record(abs(point.y - predictedY), threshold: evaluator.threshold, anchor: "top", sample: point.index)
      judgeIncoming(&context, point, lastY: lastY, reference: predictedY)
      self.state = onTimeState(point, interval: interval, perFrame: true)
    }

    /// State at an on-time point. The velocity comes from the on-time history over `velocitySpan` when
    /// available (exponential decay integrated back), otherwise from the last interval (not valid for an
    /// envelope).
    private mutating func onTimeState(_ point: FlingPoint, interval: Double, perFrame: Bool) -> FlingState {
      history.removeAll { point.time - $0.time > FlingJudge.velocitySpanLimit }
      var state = FlingState(
        index: point.index, y: point.y, time: point.time, velocity: point.displacement / max(interval, 1e-9),
        displacement: point.displacement, validVelocity: false, perFrame: perFrame)
      if let earlier = history.first(where: { point.time - $0.time >= FlingJudge.velocitySpan - 1e-6 }) {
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
      if state.validVelocity { seededWithoutVelocity = false }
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
      checkReversal(&context, point, direction: direction)
    }

    /// The point must not move against `direction`.
    private func checkReversal(_ context: inout PhaseContext, _ point: FlingPoint, direction: Double) {
      if direction != 0 && point.displacement * (direction > 0 ? 1 : -1) < -FlingJudge.reversalTolerance {
        context.fail(.motionReversed, anchor: "top", sample: point.index)
      }
    }
  }

  extension FlingWalker {
    /// At a handoff on time, the incoming post where its own step puts it: against `reference`, the chain's own
    /// prediction for this sample, within the threshold. An extra failure condition: the chain is judged as before.
    fileprivate func judgeIncoming(
      _ context: inout PhaseContext, _ point: FlingPoint, lastY: Double, reference: Double
    ) {
      guard let step = incomingSteps[point.index] else { return }
      context.record(
        abs(lastY + step - reference), threshold: evaluator.threshold, anchor: "incoming", sample: point.index)
    }
  }
#endif
