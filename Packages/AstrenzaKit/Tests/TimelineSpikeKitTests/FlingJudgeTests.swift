import Foundation
import Testing

@testable import TimelineSpikeKit

private func evaluate(_ built: TestGesture.Built, decay: Double? = nil) -> ProbePhaseResult {
  TestList.evaluate(
    TestList.record(
      .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
      decay: decay))
}

/// Replaces the deceleration with positions from `y(time since lift)`; `times` gives each sample's time
/// since the lift (default: one frame apart).
private func withDeceleration(
  _ built: TestGesture.Built, times: [Double]? = nil, position: (Double) -> Double
) -> TestGesture.Built {
  var built = built
  let lift = built.lift
  let liftTime = built.frames[lift].time
  let count = built.frames.count - lift
  let offsets = times ?? (0..<count).map { Double($0) * TestList.frameSeconds }
  built.frames.removeSubrange((lift + offsets.count)...)
  for (index, offset) in offsets.enumerated() {
    built.frames[lift + index].time = liftTime + offset
    built.frames[lift + index].top = TestList.aligned(position(offset * 1_000))
  }
  return built
}

struct FlingJudgeTests {
  @Test func realFlingPasses() {
    let result = evaluate(TestGesture().build())
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.excusedSamples.isEmpty)
    #expect(result.decayPerMillisecond.map { abs($0 - 0.998) < 0.0002 } == true)
    #expect(!result.handoffs.isEmpty)
  }

  @Test func calibrationSeesThroughPixelAlignment() {
    let built = TestGesture(decay: 0.997).build()
    let result = evaluate(built)
    #expect(
      result.decayPerMillisecond.map { abs($0 - 0.997) < 0.0002 } == true,
      "\(String(describing: result.decayPerMillisecond))")
    #expect(result.passed, "\(result.failures)")
  }

  /// Review replay (F2): 60 Hz, the same 100 pt row, y0 = 500 at the lift, two clean -8 pt intervals,
  /// then decay at 0.998/ms; +5 pt on every position from sample 1 on, with a height change at sample 1.
  @Test func reviewReplayPermanentJumpAtOnsetFails() {
    func replay(jump: Double) -> ProbePhaseResult {
      var built = TestGesture(step: -8).build()
      let lift = built.lift
      let base = built.frames[lift].top
      var displacement = -8.0
      var y = base
      for index in (lift + 1)..<built.frames.count {
        y += displacement
        if index - lift >= 2 { displacement *= pow(0.998, 1_000.0 / 60) }
        built.frames[index].top = y
        built.frames[index].shift = jump
      }
      built.frames[lift + 1].changed = [3]
      return evaluate(built)
    }
    #expect(replay(jump: 0).passed, "\(replay(jump: 0).failures)")
    let result = replay(jump: 5)
    #expect(result.verdict == .failed)
    #expect(result.maxDeviationExceeded > 3)
  }

  @Test func permanentShiftAtTheLiftFails() {
    for frames in [1, 2] {
      var built = TestGesture().build()
      for index in (built.lift + frames)..<built.frames.count { built.frames[index].shift = 1.5 }
      let result = evaluate(built)
      #expect(result.verdict == .failed, "permanent 1.5 pt \(frames) frame(s) after the lift")
    }
  }

  @Test func oneCommitShiftAtTheLiftFails() {
    for frames in [0, 1, 2] {
      var built = TestGesture().build()
      built.frames[built.lift + frames].shift = 2
      let result = evaluate(built)
      #expect(result.verdict == .failed, "one-commit 2 pt \(frames) frame(s) after the lift")
    }
  }

  @Test func midFlingShiftsFail() {
    var permanent = TestGesture().build()
    for index in (permanent.lift + 20)..<permanent.frames.count { permanent.frames[index].shift = 1.5 }
    #expect(evaluate(permanent).verdict == .failed)
    var transient = TestGesture().build()
    transient.frames[transient.lift + 20].shift = 2
    #expect(evaluate(transient).verdict == .failed)
  }

  @Test func liftSampleNotFingerLockedFails() {
    var built = TestGesture().build()
    built.frames[built.lift].shift = 4
    built.gesture.liftTime = built.frames[built.lift].time - 0.004
    #expect(evaluate(built).verdict == .failed)
  }

  /// Measured: the finger lifted 12 ms before the next UI update, and the list applied its first
  /// deceleration step in that update. The deceleration starts at the previous, finger-locked sample.
  private func deceleratingInTheLiftSample() -> TestGesture.Built {
    var built = TestGesture().build()
    let lift = built.lift
    let original = built.frames
    for index in (lift - 1)..<(original.count - 1) {
      built.frames[index].top = original[index + 1].top
      built.frames[index].finger = original[lift].finger
      built.frames[index].touching = index < lift
    }
    built.frames.removeLast()
    built.gesture.liftTime = built.frames[lift].time - 0.012
    return built
  }

  @Test func decelerationStartingInTheLiftSamplePasses() {
    let result = evaluate(deceleratingInTheLiftSample())
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
  }

  @Test func faultsWhenDeceleratingInTheLiftSampleFail() {
    for offset in [0, 1, 2] {
      var transient = deceleratingInTheLiftSample()
      transient.frames[transient.lift + offset].shift = 2
      #expect(evaluate(transient).verdict == .failed, "one-commit 2 pt at lift+\(offset)")
      var permanent = deceleratingInTheLiftSample()
      for index in (permanent.lift + offset)..<permanent.frames.count { permanent.frames[index].shift = 1.5 }
      #expect(evaluate(permanent).verdict == .failed, "permanent 1.5 pt from lift+\(offset)")
    }
  }

  @Test func earlyLiftEventIsInconclusive() {
    // The lift event preceded the previous update, and the lift sample already moved on: the onset is
    // before the lift sample and cannot be resolved.
    var built = TestGesture().build()
    let lift = built.lift
    built.gesture.liftTime = built.frames[lift - 1].time - 0.008
    built.frames[lift].top -= 6
    let result = evaluate(built)
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons.contains(.unresolvedOnset))
  }

  @Test func killedMomentumFails() {
    var built = TestGesture().build()
    let stop = built.lift + 15
    for index in stop..<built.frames.count { built.frames[index].top = built.frames[stop].top }
    #expect(evaluate(built).verdict == .failed)
  }

  @Test func decelerationCutShortFails() {
    var built = TestGesture().build()
    built.frames.removeSubrange((built.lift + 25)...)
    #expect(evaluate(built).reasons.contains(.decelerationDidNotFinish))
  }

  @Test func uncompensatedGrowthMidFlingFails() {
    var built = TestGesture().build()
    let at = built.lift + 30
    built.frames[at].changed = [2]
    for index in at..<built.frames.count { built.frames[index].shift = 40 }
    #expect(evaluate(built).verdict == .failed)
  }

  // MARK: Hitch windows

  private func velocity(_ built: TestGesture.Built) -> Double { -12 / (TestList.frameSeconds * 1_000) }

  private func trajectory(_ built: TestGesture.Built) -> (Double) -> Double {
    let top = built.frames[built.lift].top
    let speed = velocity(built)
    return { top + speed * FlingJudge.decayShape(elapsedMs: $0, decay: 0.998) }
  }

  @Test func lateFrameThatCatchesUpPasses() {
    // Frame 20 after the lift arrives 33 ms late (one dropped frame) and the list is on its trajectory.
    let built = TestGesture().build()
    var times = (0..<151).map { Double($0) * TestList.frameSeconds }
    for index in 20..<times.count { times[index] += TestList.frameSeconds }
    let result = evaluate(withDeceleration(built, times: times, position: trajectory(built)))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.excusedSamples.count == 3)
  }

  /// Measured on real flings: at normal 16.7 ms intervals the deceleration skips a frame (zero motion)
  /// and advances twice in the next (e.g. -4.33, 0.0, -8.0).
  private func stalled(at offset: Int) -> (TestGesture.Built, Int) {
    var built = TestGesture().build()
    let stall = built.lift + offset
    built.frames[stall].top = built.frames[stall - 1].top
    return (built, stall)
  }

  @Test func stallThenCatchUpPasses() {
    let (built, stall) = stalled(at: 20)
    let result = evaluate(built)
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.stalledSamples == [stall])
    // The stalled sample and the next two, like a late frame.
    #expect(result.excusedSamples == Array(stall...(stall + 2)))
  }

  @Test func stallThatNeverCatchesUpFails() {
    // The skipped frame's motion is lost for good: the first sample after the window is off the
    // trajectory by the missed step.
    var (built, stall) = stalled(at: 20)
    let clean = TestGesture().build()
    let step = clean.frames[stall].top - clean.frames[stall - 1].top
    #expect(abs(step) > 1)
    // Every later sample stays one step behind its trajectory.
    for index in (stall + 1)..<built.frames.count { built.frames[index].shift = -step }
    let result = evaluate(built)
    #expect(result.stalledSamples.contains(stall))
    #expect(result.verdict == .failed, "\(result.excusedSamples)")
  }

  @Test func stallWithAHeightChangeIsInconclusive() {
    var (built, stall) = stalled(at: 20)
    built.frames[stall].changed = [40]
    let result = evaluate(built)
    #expect(result.verdict == .inconclusive, "\(result.failures)")
    #expect(result.inconclusiveReasons.contains(.heightChangeOnUnjudgedSample))
  }

  @Test func smallMotionWhenLittleIsPredictedIsNotAStall() {
    // Near the end of the deceleration a frame without motion is ordinary.
    let built = TestGesture().build()
    let result = evaluate(built)
    #expect(result.stalledSamples.isEmpty)
  }

  /// Review hitch replay (F5): y(t) = 500 - 0.48 (1 - 0.998^t) / -ln 0.998, 50 ms added to the timestamps
  /// from index 25 on, +2 pt only at index 25. With a height change on that sample it is not judged
  /// frame by frame: never a pass (the interaction is repeated).
  @Test func reviewHitchReplayWithHeightChangeNeverPasses() {
    let built = TestGesture(step: -8).build()
    var times = (0..<120).map { Double($0) * TestList.frameSeconds }
    for index in 25..<times.count { times[index] += 0.05 }
    let top = built.frames[built.lift].top
    var replay = withDeceleration(built, times: times) {
      top - 0.48 * FlingJudge.decayShape(elapsedMs: $0, decay: 0.998)
    }
    replay.frames[replay.lift + 25].shift = 2
    replay.frames[replay.lift + 25].changed = [4]
    let result = evaluate(replay)
    #expect(result.verdict != .passed)
    #expect(result.inconclusiveReasons.contains(.heightChangeOnUnjudgedSample))
  }

  @Test func jumpInsideHitchWindowBeyondTheEnvelopeFails() {
    let built = TestGesture().build()
    var times = (0..<151).map { Double($0) * TestList.frameSeconds }
    for index in 20..<times.count { times[index] += TestList.frameSeconds }
    var shifted = withDeceleration(built, times: times, position: trajectory(built))
    shifted.frames[shifted.lift + 21].shift = -12
    #expect(evaluate(shifted).verdict == .failed)
  }

  @Test func reversalInsideHitchWindowFails() {
    let built = TestGesture().build()
    var times = (0..<151).map { Double($0) * TestList.frameSeconds }
    for index in 20..<times.count { times[index] += TestList.frameSeconds }
    var reversed = withDeceleration(built, times: times, position: trajectory(built))
    let index = reversed.lift + 21
    reversed.frames[index].top = reversed.frames[index - 1].top + 0.67
    #expect(evaluate(reversed).reasons.contains(.motionReversed))
  }

  @Test func permanentShiftInsideHitchWindowIsCaughtAtTheExit() {
    let built = TestGesture().build()
    var times = (0..<151).map { Double($0) * TestList.frameSeconds }
    for index in 20..<times.count { times[index] += TestList.frameSeconds }
    var shifted = withDeceleration(built, times: times, position: trajectory(built))
    for index in (shifted.lift + 21)..<shifted.frames.count { shifted.frames[index].shift = 1.5 }
    #expect(evaluate(shifted).verdict == .failed)
  }

  @Test func hitchRightAfterTheLiftWithoutVelocityIsJudgedFromTheOnsetFit() {
    let built = TestGesture().build()
    var times = (0..<151).map { Double($0) * TestList.frameSeconds }
    for index in 1..<times.count { times[index] += TestList.frameSeconds }
    let result = evaluate(withDeceleration(built, times: times, position: trajectory(built)))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
  }

  @Test func tooManyHitchesFail() {
    let built = TestGesture().build()
    var times: [Double] = [0]
    for index in 1..<151 { times.append(times[index - 1] + TestList.frameSeconds * (index.isMultiple(of: 4) ? 2 : 1)) }
    let result = evaluate(withDeceleration(built, times: times, position: trajectory(built)))
    #expect(
      result.reasons.contains { if case .tooManyExcusedSamples = $0 { true } else { false } },
      "\(result.failures) \(result.inconclusive)")
  }

  @Test func excusedSamplesFollowLateIntervals() {
    let times = [0.0, 0.016, 0.033, 0.066, 0.083, 0.1, 0.116, 0.133]
    let excused = FlingJudge.excusedSamples(timestamps: times)
    #expect(excused == [false, false, false, true, true, true, false, false])
  }

  @Test func calibrationExcludesIntervalsTouchingExcusedSamples() {
    let times = (0..<80).map { Double($0) * TestList.frameSeconds }
    var positions: [Double?] = times.map { 500 - 0.6 * FlingJudge.decayShape(elapsedMs: $0 * 1_000, decay: 0.997) }
    var excused = Array(repeating: false, count: 80)
    excused[30] = true
    positions[31] = (positions[31] ?? 0) - 30
    excused[31] = true
    let decay = DecayCalibration.calibrate(
      timestamps: times, positions: positions, excused: excused, changed: Array(repeating: false, count: 80))
    #expect(decay.map { abs($0 - 0.997) < 0.0001 } == true)
  }
}
