import Foundation
import Testing

@testable import TimelineSpikeKit

private func evaluate(_ built: TestGesture.Built) -> ProbePhaseResult {
  TestList.evaluate(
    TestList.record(
      .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
      decay: nil))
}

/// The start of a fling's deceleration (`DeviationEvaluator.resolveOnset`).
struct FlingOnsetTests {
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

  /// Measured (local gate, the recorded trace of `FlingReleaseTests`): UIKit applied the release about 2 ms into
  /// the first deceleration frame, so the first step fell short of the fit and the steps after it were whole.
  private func releasedIntoTheFirstFrame(delayMs: Double) -> TestGesture.Built {
    var built = TestGesture(step: -7.5).build()
    for index in (built.lift + 1)..<built.frames.count {
      let elapsed = (built.frames[index].time - built.liftTime) * 1_000 - delayMs
      built.frames[index].top = TestList.aligned(
        built.liftTop + built.velocity * FlingJudge.decayShape(elapsedMs: elapsed, decay: built.decay))
    }
    return built
  }

  /// Judged per frame against the short first step, the whole second step reads as about 1 pt too long; the
  /// first step is credited with what the steps after it show it short by (`releaseShortfall`).
  @Test func aReleaseIntoTheFirstDecelerationFramePasses() {
    let result = evaluate(releasedIntoTheFirstFrame(delayMs: 2.2))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
  }

  /// The release does not hide a shift of the whole list in the first steps: permanent 1.5 pt (in the first
  /// step against the fling, the fault matrix's; in the second either way) or one commit of 2 pt either way.
  /// (With the fling in the first step, 1.5 pt leaves about what the late release left short: the known limit
  /// of decision 0001.)
  @Test func faultsAfterAReleaseIntoTheFirstFrameFail() {
    for offset in [1, 2] {
      for points in offset == 1 ? [1.5] : [1.5, -1.5] {
        var permanent = releasedIntoTheFirstFrame(delayMs: 2.2)
        for index in (permanent.lift + offset)..<permanent.frames.count { permanent.frames[index].shift = points }
        #expect(evaluate(permanent).verdict == .failed, "permanent \(points) pt from lift+\(offset)")
      }
      for points in [2.0, -2.0] {
        var transient = releasedIntoTheFirstFrame(delayMs: 2.2)
        transient.frames[transient.lift + offset].shift = points
        #expect(evaluate(transient).verdict == .failed, "one commit of \(points) pt at lift+\(offset)")
      }
    }
  }

  /// Measured (CI): a touch was not delivered two frames before the lift (finger and content stood still
  /// for a frame, then caught up in the next), and the first deceleration step came out 2 pt short.
  /// Measured (home replay): with the touch skipped three frames before the lift it came out 1.1 pt short.
  private func touchGapBeforeLift(lagging: Double, offset: Int = 2) -> TestGesture.Built {
    var built = TestGesture().build()
    let gap = built.lift - offset
    built.frames[gap].finger = built.frames[gap - 1].finger
    built.frames[gap].top = built.frames[gap - 1].top
    for index in (built.lift + 1)..<built.frames.count { built.frames[index].shift = lagging }
    return built
  }

  @Test func touchGapBeforeTheLiftIsInconclusive() {
    let result = evaluate(touchGapBeforeLift(lagging: 2))
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift))
    #expect(evaluate(touchGapBeforeLift(lagging: 0)).verdict == .inconclusive, "never a pass")
  }

  @Test func touchGapThreeFramesBeforeTheLiftIsInconclusive() {
    for lagging in [1.1, 2] {
      let result = evaluate(touchGapBeforeLift(lagging: lagging, offset: 3))
      #expect(result.verdict == .inconclusive, "lagging \(lagging) pt")
      #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "lagging \(lagging) pt")
    }
    #expect(evaluate(touchGapBeforeLift(lagging: 0, offset: 3)).verdict == .inconclusive, "never a pass")
  }

  @Test func touchGapsElsewhereAreJudged() {
    for offset in [1, 4, 5] {
      var built = TestGesture().build()
      let gap = built.lift - offset
      built.frames[gap].finger = built.frames[gap - 1].finger
      built.frames[gap].top = built.frames[gap - 1].top
      let result = evaluate(built)
      #expect(!result.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
    }
  }

  /// After a touch gap the first deceleration step goes unjudged and the rest is judged frame to frame: a
  /// fault later in the deceleration still fails the phase, which still lists the touch gap.
  @Test func aFailureAfterATouchGapFails() {
    for offset in [2, 3] {
      var early = touchGapBeforeLift(lagging: 0, offset: offset)
      early.frames[early.lift + 4].shift = 2
      #expect(evaluate(early).verdict == .failed, "one-commit 2 pt at lift+4, gap at lift-\(offset)")
      var transient = touchGapBeforeLift(lagging: 0, offset: offset)
      transient.frames[transient.lift + 20].shift = 2
      let transientResult = evaluate(transient)
      #expect(transientResult.verdict == .failed, "one-commit 2 pt, gap at lift-\(offset)")
      #expect(transientResult.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
      var permanent = touchGapBeforeLift(lagging: 0, offset: offset)
      for index in (permanent.lift + 20)..<permanent.frames.count { permanent.frames[index].shift = 1.5 }
      #expect(evaluate(permanent).verdict == .failed, "permanent 1.5 pt, gap at lift-\(offset)")
    }
  }

  /// After a touch gap only the first deceleration step goes unjudged, pinned from both sides: a lasting shift
  /// that starts in the second step, or a one-commit jump in the first step (undone in the second), fails at
  /// the sample after the seed, judged per frame against the seed's step; a lasting shift that starts in the
  /// first step is the decided unjudged case and never fails.
  @Test func onlyTheFirstStepGoesUnjudgedAfterATouchGap() {
    for offset in [2, 3] {
      var second = touchGapBeforeLift(lagging: 0, offset: offset)
      for index in (second.lift + 2)..<second.frames.count { second.frames[index].shift = 1.5 }
      let secondResult = evaluate(second)
      #expect(secondResult.verdict == .failed, "lasting 1.5 pt from lift+2, gap at lift-\(offset)")
      #expect(secondResult.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
      var jump = touchGapBeforeLift(lagging: 0, offset: offset)
      jump.frames[jump.lift + 1].shift = 2
      #expect(evaluate(jump).verdict == .failed, "one-commit 2 pt at lift+1, gap at lift-\(offset)")
      for lagging in [1.5, 5] {
        let first = evaluate(touchGapBeforeLift(lagging: lagging, offset: offset))
        #expect(first.verdict == .inconclusive, "lasting \(lagging) pt from lift+1, gap at lift-\(offset)")
        #expect(first.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
      }
    }
  }

  /// A late frame after a touch gap is judged in its hitch window's envelope by the model seeded after the
  /// first step: 12 ms late, the trajectory is about 4.4 pt further on than the frame's own position, so a
  /// jump of 8 pt ahead leaves the envelope.
  @Test func aHitchAfterATouchGapIsJudged() {
    var built = touchGapBeforeLift(lagging: 0, offset: 3)
    let late = built.lift + 20
    built.frames[late].time += 0.012
    built.frames[late].shift = -8
    #expect(evaluate(built).verdict == .failed)
  }

  /// After a touch gap the model seeds from one pixel-aligned step (`FlingWalker.startAfterFirstStep`), which
  /// is no trajectory reference: a late frame or a stall right after the seed, whose window exit would be
  /// judged on that trajectory, never fails a correct fling. Fast flings (12 and 20 pt per frame at 60 Hz, 10
  /// pt per frame at 120 Hz) at several sub-pixel phases, the late frame or stall one to three frames after
  /// the seed (the sample after the lift's next one: the walk starts there without a previous position).
  @Test func aHitchRightAfterTheSeedOfATouchGapIsNotJudgedOnOneStep() {
    let speeds = [(-12.0, 60.0), (-20, 60), (-10, 120)].map { step, hertz in
      var gesture = TestGesture()
      gesture.step = step
      gesture.frameSeconds = 1 / hertz
      gesture.decelerationFrames = Int(2.5 * hertz)
      return gesture
    }
    for speed in speeds {
      for gap in [2, 3] {
        for phase in [0.0, 1.0 / 9, 2.0 / 9] {
          for after in 1...3 {
            for stall in [false, true] {
              var gesture = speed
              gesture.startTop += phase
              var built = gesture.build()
              let skipped = built.lift - gap
              built.frames[skipped].finger = built.frames[skipped - 1].finger
              built.frames[skipped].top = built.frames[skipped - 1].top
              let hitch = built.lift + 2 + after
              if stall {
                built.frames[hitch].top = built.frames[hitch - 1].top
              } else {
                built.frames.remove(at: hitch)
              }
              let result = evaluate(built)
              let label =
                "\(speed.step) pt at \(Int((1 / speed.frameSeconds).rounded())) Hz, gap at lift-\(gap), phase \(phase), "
                + "\(stall ? "stall" : "late frame") at seed+\(after): \(result.failures)"
              #expect(result.verdict == .inconclusive, "\(label)")
              #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "\(label)")
            }
          }
        }
      }
    }
  }

  /// The lift sample is still judged finger-locked after a touch gap.
  @Test func aLiftSampleOffTheFingerAfterATouchGapFails() {
    var built = touchGapBeforeLift(lagging: 0, offset: 3)
    built.frames[built.lift].shift = 4
    #expect(evaluate(built).verdict == .failed)
  }

  @Test func theSameOnsetLagWithoutATouchGapFails() {
    var built = TestGesture().build()
    for index in (built.lift + 1)..<built.frames.count { built.frames[index].shift = 2 }
    #expect(evaluate(built).verdict == .failed)
  }

  @Test func liftSampleAheadOfTheFingerFails() {
    // The finger moved into the lift sample, so the list still follows it there (the origin comes from
    // the finger record, never from the anchor): a lift sample already 6 pt further on is a jump, even
    // with the lift event before the previous update.
    var built = TestGesture().build()
    let lift = built.lift
    built.gesture.liftTime = built.frames[lift - 1].time - 0.008
    built.frames[lift].top -= 6
    let result = evaluate(built)
    #expect(result.verdict == .failed)
  }

  @Test func originComesFromTheFingerRecord() {
    let moving = TestGesture().build()
    let samples = TestList.samples(moving.frames, scroll: true)
    #expect(FlingOnset.origin(samples: samples, lift: moving.lift) == moving.lift)
    let still = deceleratingInTheLiftSample()
    let stillSamples = TestList.samples(still.frames, scroll: true)
    #expect(FlingOnset.origin(samples: stillSamples, lift: still.lift) == still.lift - 1)
  }

  /// Measured (static seed 5): the finger moved one pixel into the lift sample (703 to 703.333..., a
  /// difference of 0.33333333333326 in floating point) and the list followed it there: the lift sample is
  /// finger-locked, so it is the origin.
  @Test func onePixelFingerMoveIntoTheLiftIsAMove() {
    let id = TimelineRowID("r")
    let fingers = [696.3333333333333, 703, 703.3333333333333, 703.3333333333333]
    let samples = fingers.enumerated().map { index, finger in
      ProbeSample(
        timestamp: Double(index) / 60, topAnchor: AnchorObservation(rowID: id, minY: 500, height: 100),
        fingerY: finger, frame: index, touching: index < 2)
    }
    #expect(abs(fingers[2] - fingers[1]) < FlingJudge.stallMotion, "the trace is below 1/3 in floating point")
    #expect(FlingOnset.origin(samples: samples, lift: 2) == 2)
  }
}
