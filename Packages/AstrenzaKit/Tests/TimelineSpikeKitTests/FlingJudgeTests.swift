import Foundation
import Testing

@testable import TimelineSpikeKit

private let anchorID = TimelineRowID("e00200")
private let viewport = ProbeViewport(minY: 100, maxY: 800)
private let frameMs = 1_000.0 / 60

/// A fling sampled at 60 Hz: sample 0 at the lift, the lift interval moves `liftMove`, then the
/// displacement starts at `initial` and decays by `decay` per millisecond. Positions are pixel aligned
/// (1/3 pt) like on a 3x screen.
private func fling(
  frames: Int = 150, start: Double = 600, liftMove: Double = -8, initial: Double = -8, decay: Double = 0.998
) -> [(time: Double, y: Double)] {
  var exact = [start, start + liftMove]
  var displacement = initial
  while exact.count < frames {
    exact.append(exact[exact.count - 1] + displacement)
    displacement *= pow(decay, frameMs)
  }
  return exact.enumerated().map { (Double($0.offset) * frameMs / 1_000, ($0.element * 3).rounded() / 3) }
}

/// Drops frame `index`: the next sample arrives two frames after the previous one, but the list has only
/// advanced by one frame (lag); the sample after that has caught up.
private func dropFrame(_ points: [(time: Double, y: Double)], at index: Int) -> [(time: Double, y: Double)] {
  var result = points
  result[index + 1].y = points[index].y
  result.remove(at: index)
  return result
}

private func evaluate(_ points: [(time: Double, y: Double)], decay: Double? = nil) -> ProbePhaseResult {
  let samples = points.map {
    ProbeSample(timestamp: $0.time, topAnchor: AnchorObservation(rowID: anchorID, minY: $0.y, height: 120))
  }
  let record = ProbePhaseRecord(
    stepIndex: 5, kind: .fling, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: samples.count,
    samples: samples, decayPerMillisecond: decay ?? DecayCalibration.calibrate(samples: samples))
  return DeviationEvaluator().evaluate(seed: 7, phase: record)
}

private func reasons(_ result: ProbePhaseResult) -> [ProbeFailureReason] {
  result.failures.map(\.reason)
}

struct FlingJudgeTests {
  @Test func calibrationSeesThroughPixelAlignment() {
    let samples = fling().map {
      ProbeSample(timestamp: $0.time, topAnchor: AnchorObservation(rowID: anchorID, minY: $0.y, height: 120))
    }
    let decay = DecayCalibration.calibrate(samples: samples)
    #expect(decay.map { abs($0 - 0.998) < 0.0002 } == true, "\(String(describing: decay))")
  }

  @Test func pixelAlignedFlingPasses() {
    let result = evaluate(fling())
    #expect(result.passed, "\(result.failures)")
    #expect(result.excusedSamples.isEmpty)
  }

  @Test func liftIntervalWithFingerMovementDoesNotSeed() {
    // The lift interval still carries the last finger movement (17 pt), then the deceleration starts at 8.
    let result = evaluate(fling(liftMove: -17))
    #expect(result.passed, "\(result.failures)")
  }

  @Test func decelerationStartingFramesAfterTheLiftPasses() {
    // Still for three frames after the lift, a partial first frame, then the deceleration.
    let base = fling(liftMove: 0)
    var points = base
    for index in 1...3 { points[index].y = base[0].y }
    for index in 4..<points.count { points[index].y = base[index - 3].y - 1.67 }
    let result = evaluate(points)
    #expect(result.passed, "\(result.failures)")
  }

  @Test func hitchLagAndCatchUpPasses() {
    let result = evaluate(dropFrame(fling(), at: 40))
    #expect(result.passed, "\(result.failures)")
    #expect(result.excusedSamples == [40, 41, 42])
    #expect(result.maxEnvelopeWidth > 2)
  }

  @Test func hitchAtTheLiftPasses() {
    let result = evaluate(dropFrame(fling(liftMove: -17), at: 1))
    #expect(result.passed, "\(result.failures)")
    #expect(result.excusedSamples == [1, 2, 3])
  }

  @Test func jumpInsideHitchWindowBeyondTheEnvelopeFails() {
    var points = dropFrame(fling(), at: 40)
    points[41].y += 12
    let result = evaluate(points)
    #expect(reasons(result).contains { if case .deviationExceeded = $0 { true } else { false } })
  }

  @Test func reversalInsideHitchWindowFails() {
    var points = dropFrame(fling(), at: 40)
    points[41].y = points[40].y + 0.67
    points[42].y = points[40].y
    #expect(reasons(evaluate(points)).contains(.motionReversed))
  }

  @Test func persistentShiftInsideHitchWindowIsCaughtAtTheExit() {
    var points = dropFrame(fling(), at: 40)
    for index in 41..<points.count { points[index].y += 1.5 }
    let result = evaluate(points)
    #expect(!result.passed)
    #expect(result.failures.contains { $0.sampleIndex == 43 })
  }

  @Test func stopDuringHitchAtTheEndPasses() {
    // Slow tail (about 0.17 pt per frame): the list stops during a long hitch.
    var points = fling(frames: 120, initial: -0.4, decay: 0.9995)
    points = dropFrame(dropFrame(dropFrame(points, at: 90), at: 90), at: 90)
    for index in 90..<points.count { points[index].y = points[89].y }
    let result = evaluate(points, decay: 0.9995)
    #expect(!reasons(result).contains { if case .deviationExceeded = $0 { true } else { false } }, "\(result.failures)")
  }

  @Test func tooManyHitchesFail() {
    var points = fling(frames: 200)
    for index in stride(from: 150, to: 10, by: -4) { points = dropFrame(points, at: index) }
    let result = evaluate(points, decay: 0.998)
    #expect(reasons(result).contains { if case .tooManyExcusedSamples = $0 { true } else { false } })
  }

  @Test func excusedSamplesFollowLateIntervals() {
    let times = [0, 16.7, 33.3, 66.7, 83.3, 100, 116.7, 133.3].map { $0 / 1_000 }
    let excused = FlingJudge.excusedSamples(timestamps: times)
    #expect(excused == [false, false, false, true, true, true, false, false])
  }
}
