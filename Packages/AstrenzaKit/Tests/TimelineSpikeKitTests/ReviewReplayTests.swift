import Foundation
import Testing

@testable import TimelineSpikeKit

private func evaluate(_ built: TestGesture.Built, kind: ProbePhaseKind = .fling) -> ProbePhaseResult {
  TestList.evaluate(record(built, kind: kind))
}

private func record(_ built: TestGesture.Built, kind: ProbePhaseKind = .fling) -> ProbePhaseRecord {
  TestList.record(
    kind, TestList.samples(built.frames, scroll: true), gesture: built.gesture,
    liftIndex: kind == .fling ? built.liftIndex : nil)
}

/// Permanent `points` on every frame from `index` on.
private func shifted(_ built: TestGesture.Built, from index: Int, by points: Double) -> TestGesture.Built {
  var built = built
  for frame in index..<built.frames.count { built.frames[frame].shift += points }
  return built
}

/// The list applied its first deceleration step in the lift sample: the finger did not move into it.
private func deceleratingInTheLiftSample(_ gesture: TestGesture = TestGesture()) -> TestGesture.Built {
  var built = gesture.build()
  let lift = built.lift
  let original = built.frames
  for index in (lift - 1)..<(original.count - 1) {
    built.frames[index].top = original[index + 1].top
    built.frames[index].finger = original[lift].finger
    built.frames[index].touching = index < lift
  }
  built.frames.removeLast()
  return built
}

/// Replays of the G1b re-review (N1-N4). Each must fail or be inconclusive, never pass, in both
/// directions; a tagged change is a batch tagged on that sample.
struct ReviewReplayTests {
  // MARK: N1 lift and onset

  /// N1: 60 Hz, 3x pixel alignment, finger from 600 pt, three still samples, 20 samples at -24 pt and a
  /// final -12 pt finger step. A permanent -13 1/3 pt step on the actual finger-locked lift passed at
  /// 0.840 pt reported; with -12 pt per sample, -7 pt passed at 0.913 pt.
  @Test(arguments: [(-24.0, 40.0 / 3), (-12, 7)])
  func reviewReplayStepOnTheFingerLockedLiftNeverPasses(step: Double, points: Double) {
    for sign in [-1.0, 1.0] {
      for tagged in [false, true] {
        var built = shifted(
          TestGesture(step: step).build(), from: TestGesture(step: step).build().lift, by: sign * points)
        if tagged { built.frames[built.lift].changed = [2] }
        let result = evaluate(built)
        #expect(result.verdict != .passed, "\(sign * points) pt tagged \(tagged)")
        if !tagged {
          #expect(result.verdict == .failed, "\(sign * points) pt on the lift without a batch")
        } else {
          #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.liftSample)) || result.verdict == .failed)
        }
      }
    }
  }

  /// N1, early deceleration: the finger did not move into the lift sample, so the list already took its
  /// first deceleration step there; a step on that lift sample, tagged or not.
  @Test func stepOnAnEarlyDecelerationLiftNeverPasses() {
    let clean = deceleratingInTheLiftSample(TestGesture(step: -24))
    #expect(evaluate(clean).passed, "\(evaluate(clean).failures)")
    for points in [-40.0 / 3, 40.0 / 3, -2, 2] {
      for tagged in [false, true] {
        var built = shifted(clean, from: clean.lift, by: points)
        if tagged { built.frames[built.lift].changed = [2] }
        let result = evaluate(built)
        #expect(result.verdict != .passed, "\(points) pt tagged \(tagged)")
        if !tagged { #expect(result.verdict == .failed, "\(points) pt without a batch") }
      }
    }
  }

  /// N1: with 3x pixel alignment and a -10 pt/frame input, a tagged +4/3 pt permanent step on the first
  /// post-lift sample passed (0.963 pt); 1.5 pt steps there are covered without a batch too.
  @Test func stepOnTheFirstPostLiftSampleNeverPasses() {
    for points in [-4.0 / 3, 4.0 / 3] {
      var built = shifted(TestGesture(step: -10).build(), from: TestGesture(step: -10).build().lift + 1, by: points)
      built.frames[built.lift + 1].changed = [2]
      let result = evaluate(built)
      #expect(result.verdict != .passed, "tagged \(points) pt")
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.onset)) || result.verdict == .failed)
    }
    for points in [-1.5, 1.5] {
      let base = TestGesture().build()
      #expect(evaluate(shifted(base, from: base.lift + 1, by: points)).verdict == .failed, "\(points) pt")
      let early = deceleratingInTheLiftSample()
      #expect(evaluate(shifted(early, from: early.lift + 1, by: points)).verdict == .failed, "early \(points) pt")
    }
  }

  /// N1: tagged errors of 0.035 x decayShape(t) through the onset, held constant after 200 ms (5.77 pt of
  /// permanent displacement, 0.385 pt reported): the fitted speed absorbed the drift.
  @Test func reviewReplayDriftThroughTheOnsetNeverPasses() {
    for sign in [-1.0, 1.0] {
      var built = TestGesture().build()
      let lift = built.lift
      let liftTime = built.frames[lift].time
      for index in (lift + 1)..<built.frames.count {
        let elapsed = min((built.frames[index].time - liftTime) * 1_000, 200)
        built.frames[index].shift = sign * 0.035 * FlingJudge.decayShape(elapsedMs: elapsed, decay: 0.998)
        if elapsed < 200 { built.frames[index].changed = [2] }
      }
      let result = evaluate(built)
      #expect(result.verdict != .passed, "sign \(sign)")
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.onset)) || result.verdict == .failed)
    }
  }

  // MARK: N2 first touched sample

  /// N2: a 5 pt displacement already present on sample zero of a delivered fling, sample zero flagged,
  /// the shifted content following the finger thereafter. Flagged: inconclusive. Not flagged, against the
  /// commit before the touch-down: fails.
  @Test func reviewReplayFirstSampleShiftNeverPasses() {
    for points in [-5.0, 5] {
      let clean = TestGesture().build()
      var built = shifted(clean, from: 0, by: points)
      built.frames[0].changed = [2]
      var flagged = record(built)
      flagged.preTouchSample = ProbeSample(
        timestamp: -TestList.frameSeconds, topAnchor: nil, rows: TestList.rows(clean.frames[0]))
      let result = TestList.evaluate(flagged)
      #expect(result.verdict == .inconclusive, "\(points) pt flagged: \(result.failures)")
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)))

      var unflagged = record(shifted(clean, from: 0, by: points))
      unflagged.preTouchSample = ProbeSample(
        timestamp: -TestList.frameSeconds, topAnchor: nil, rows: TestList.rows(clean.frames[0]))
      #expect(TestList.evaluate(unflagged).verdict == .failed, "\(points) pt against the pre-touch commit")

      var carried = record(shifted(clean, from: 0, by: points))
      carried.commitsSinceChangeBeforeStart = 2
      #expect(TestList.evaluate(carried).inconclusiveReasons.contains(.mutationOverlaps(.firstSample)))
    }
    var pre = record(TestGesture().build())
    pre.preTouchSample = ProbeSample(
      timestamp: -TestList.frameSeconds, topAnchor: nil, rows: TestList.rows(TestGesture().build().frames[0]))
    #expect(TestList.evaluate(pre).passed, "a still first sample against the pre-touch commit")
  }

  /// Carry 3: sample 0 is in the window. Carry 4: the pre-touch commit (its reference) is. Carry 5: judged.
  @Test func dragFirstSampleInABatchWindowIsInconclusive() {
    let built = TestGesture(lift: false).build()
    for carry in [3, 4] {
      var drag = record(built, kind: .drag)
      drag.commitsSinceChangeBeforeStart = carry
      let result = TestList.evaluate(drag)
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)), "carry \(carry)")
    }
    var later = record(built, kind: .drag)
    later.commitsSinceChangeBeforeStart = 5
    #expect(TestList.evaluate(later).passed, "a batch five commits before the phase")
  }

  // MARK: N3 incoming row on a handoff

  /// N3: viewport from 100 pt; the old 100 pt row has left it and is observed at -5 pt; the next scripted
  /// -10 pt step moves it to -15 pt and grows it 5 pt. The incoming row (the next row, which contains the
  /// ruler and is more than half visible, so the R6 successor), visible before, should move from 95 to 85 pt;
  /// it ends at 90 pt and its next step is normal.
  private func incomingReplay(tagged: Bool, incomingEnd: Double = 90) -> ProbePhaseResult {
    let viewport = ProbeViewport(minY: 100, maxY: 800)
    let old = TimelineRowID("r001")
    let incoming = TimelineRowID("r002")
    let below = TimelineRowID("r003")
    func row(_ id: TimelineRowID, _ y: Double, _ height: Double, _ order: Int) -> RowObservation {
      RowObservation(
        rowID: id, minY: y, height: height, order: order, visible: viewport.isVisible(minY: y, height: height))
    }
    let orders = [RowOrder(rowID: old, order: 1), RowOrder(rowID: incoming, order: 2)]
    let samples = [
      ProbeSample(
        timestamp: 0, topAnchor: AnchorObservation(rowID: old, minY: 5, height: 100), frame: 0,
        rows: [row(old, 5, 100, 1), row(incoming, 105, 100, 2), row(below, 205, 100, 3)], anchorOrders: orders),
      ProbeSample(
        timestamp: 1.0 / 60, topAnchor: AnchorObservation(rowID: old, minY: -5, height: 100), intendedScrollDelta: 10,
        frame: 1, rows: [row(old, -5, 100, 1), row(incoming, 95, 100, 2), row(below, 195, 100, 3)],
        anchorOrders: orders),
      ProbeSample(
        timestamp: 2.0 / 60, topAnchor: AnchorObservation(rowID: incoming, minY: incomingEnd, height: 100),
        intendedScrollDelta: 10, heightChangeApplied: tagged, frame: 2,
        rows: [row(old, -15, 105, 1), row(incoming, incomingEnd, 100, 2), row(below, incomingEnd + 100, 100, 3)],
        changedRows: tagged ? [old] : [], changedOrders: tagged ? [1] : [], anchorOrders: orders),
      ProbeSample(
        timestamp: 3.0 / 60, topAnchor: AnchorObservation(rowID: incoming, minY: incomingEnd - 10, height: 100),
        intendedScrollDelta: 10, frame: 3,
        rows: [
          row(old, -25, 105, 1), row(incoming, incomingEnd - 10, 100, 2), row(below, incomingEnd + 90, 100, 3),
        ],
        anchorOrders: orders),
    ]
    let record = ProbePhaseRecord(
      stepIndex: 0, kind: .scriptedScroll, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 4,
      samples: samples)
    return TestList.evaluate(record)
  }

  @Test func reviewReplayIncomingRowJumpOnAHandoffNeverPasses() {
    #expect(incomingReplay(tagged: false, incomingEnd: 85).passed, "the incoming row moved as scrolled")
    for end in [90.0, 80] {
      let untagged = incomingReplay(tagged: false, incomingEnd: end)
      #expect(untagged.verdict == .failed, "incoming row at \(end) without a batch")
      #expect(untagged.failures.contains { $0.anchor == "incoming" })
      let tagged = incomingReplay(tagged: true, incomingEnd: end)
      #expect(tagged.verdict != .passed, "incoming row at \(end) with the growth tagged")
      #expect(tagged.inconclusiveReasons.contains(.mutationOverlaps(.handoff)) || tagged.verdict == .failed)
    }
  }

  // MARK: N4 window exit and stall boundary

  /// N4: a 50 ms delay from lift+105 at 60 Hz (low speed); the list holds its position for the three
  /// excused samples and resumes on the exit with a permanent shift, tagged on the exit sample or not.
  private func lowSpeedExit(shift: Double, tagged: Bool) -> ProbePhaseResult {
    var built = TestGesture().build()
    let lift = built.lift
    let late = lift + 105
    for index in late..<built.frames.count { built.frames[index].time += 0.05 }
    let liftTime = built.frames[lift].time
    let top = built.frames[lift].top
    let velocity = -12 / (TestList.frameSeconds * 1_000)
    for index in (lift + 1)..<built.frames.count {
      let elapsed = (built.frames[index].time - liftTime) * 1_000
      built.frames[index].top = TestList.aligned(
        top + velocity * FlingJudge.decayShape(elapsedMs: elapsed, decay: 0.998))
    }
    for index in late..<(late + 3) { built.frames[index].top = built.frames[late - 1].top }
    for index in (late + 3)..<built.frames.count { built.frames[index].shift = shift }
    if tagged { built.frames[late + 3].changed = [2] }
    return TestList.evaluate(
      TestList.record(
        .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: lift, decay: 0.998))
  }

  @Test func reviewReplayLowSpeedWindowExitNeverPasses() {
    for shift in [-1.3, 1.3] {
      for tagged in [false, true] {
        let result = lowSpeedExit(shift: shift, tagged: tagged)
        #expect(result.verdict != .passed, "\(shift) pt tagged \(tagged): \(result.maxDeviation)")
      }
    }
  }

  /// N4: observed 0.328 pt with more than 0.5 pt predicted is a stall (no 0.01 pt allowance); a
  /// one-pixel step of exactly 1/3 pt is motion.
  @Test func stallBoundaryIsExactlyOneThirdPoint() {
    func moving(by moved: Double) -> (ProbePhaseResult, Int) {
      var built = TestGesture().build()
      let stall = built.lift + 10
      let correction = (built.frames[stall - 1].top - moved) - built.frames[stall].top
      for index in stall..<built.frames.count { built.frames[index].shift = correction }
      return (evaluate(built), stall)
    }
    let (below, stall) = moving(by: 0.328)
    #expect(below.stalledSamples.contains(stall), "\(below.stalledSamples)")
    let (pixel, _) = moving(by: 1.0 / 3)
    #expect(!pixel.stalledSamples.contains(stall), "\(pixel.stalledSamples)")
  }
}
