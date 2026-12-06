import Foundation
import Testing

@testable import TimelineSpikeKit

private let seed: UInt64 = 42
private let viewport = ProbeViewport(minY: 100, maxY: 800)
private let anchorID = TimelineRowID("e00100")
private let frame = 1.0 / 60

private func sample(
  _ index: Int, y: Double?, id: TimelineRowID = anchorID, height: Double = 120, delta: Double = 0,
  finger: Double? = nil, secondary: AnchorObservation? = nil
) -> ProbeSample {
  ProbeSample(
    timestamp: Double(index) * frame, topAnchor: AnchorObservation(rowID: id, minY: y, height: height),
    secondaryAnchor: secondary, intendedScrollDelta: delta, fingerY: finger)
}

private func phase(
  _ kind: ProbePhaseKind, _ samples: [ProbeSample], expected: Int? = nil, secondary: Bool = false,
  saved: Double? = nil, decay: Double? = nil
) -> ProbePhaseRecord {
  ProbePhaseRecord(
    stepIndex: 0, kind: kind, checksSecondaryAnchor: secondary, viewport: viewport,
    expectedFrames: expected ?? samples.count, samples: samples, savedAnchorMinY: saved, decayPerMillisecond: decay)
}

private func evaluate(_ record: ProbePhaseRecord) -> ProbePhaseResult {
  DeviationEvaluator().evaluate(seed: seed, phase: record)
}

private func reasons(_ result: ProbePhaseResult) -> [ProbeFailureReason] {
  result.failures.map(\.reason)
}

/// Positions of a decelerating scroll: displacement per frame decays by `decay^frameMs`.
private func flingPositions(start: Double, initial: Double, frames: Int, decay: Double = 0.998) -> [Double] {
  var positions = [start]
  var displacement = initial
  for _ in 1..<frames {
    positions.append(positions[positions.count - 1] + displacement)
    displacement *= pow(decay, frame * 1_000)
  }
  return positions
}

struct DeviationEvaluatorStaticTests {
  @Test func staticPhaseWithSubPointNoisePasses() {
    let samples = (0..<120).map { sample($0, y: 300 + ($0.isMultiple(of: 2) ? 0.4 : -0.3)) }
    let result = evaluate(phase(.resolves, samples))
    #expect(result.passed, "\(result.failures)")
    #expect(result.maxDeviation <= 1.0)
  }

  @Test func exactlyOnePointIsInclusive() {
    let samples = (0..<10).map { sample($0, y: $0 == 5 ? 301 : 300) }
    #expect(evaluate(phase(.idle, samples)).passed)
  }

  @Test func oneFrameTransientJumpFails() {
    let samples = (0..<120).map { sample($0, y: $0 == 60 ? 302 : 300) }
    let result = evaluate(phase(.resolves, samples))
    #expect(!result.passed)
    #expect(reasons(result) == [.deviationExceeded(points: 2)])
    #expect(result.failures.first?.sampleIndex == 60)
    #expect(result.failures.first?.description.contains("seed 42") == true)
  }

  @Test func ninetyPercentCompensationFails() {
    // 100 pt of growth above the anchor, 90 pt compensated: the anchor ends 10 pt lower.
    let samples = (0..<60).map { sample($0, y: $0 < 30 ? 300 : 310) }
    let result = evaluate(phase(.resolves, samples))
    #expect(!result.passed)
    #expect(result.maxDeviation == 10)
  }

  @Test func missingAnchorFrameFails() {
    let samples = (0..<60).map { sample($0, y: $0 == 20 ? nil : 300) }
    let result = evaluate(phase(.topInserts, samples))
    #expect(reasons(result) == [.missingAnchor])
  }

  @Test func noAnchorAtAllFails() {
    var samples = (0..<10).map { sample($0, y: 300) }
    samples[3] = ProbeSample(timestamp: 3 * frame, topAnchor: nil)
    #expect(reasons(evaluate(phase(.idle, samples))) == [.missingAnchor])
  }

  @Test func zeroSizedMarkerFails() {
    let samples = (0..<10).map { sample($0, y: 300, height: $0 == 4 ? 0 : 120) }
    #expect(reasons(evaluate(phase(.gapLoad, samples))) == [.zeroSizedAnchor])
  }

  @Test func anchorJumpingOutOfViewportDuringResolvesFails() {
    let samples = (0..<30).map { sample($0, y: $0 == 15 ? 900 : 300) }
    let result = evaluate(phase(.resolves, samples))
    #expect(reasons(result).contains(.anchorLeftViewport))
    #expect(reasons(result).contains(.deviationExceeded(points: 600)))
  }

  @Test func repickOutsideScrollPhasesFails() {
    let samples = (0..<10).map { sample($0, y: 300, id: TimelineRowID($0 < 5 ? "a" : "b")) }
    #expect(reasons(evaluate(phase(.resolves, samples))) == [.illegalRepick])
  }

  @Test func deadProbeFails() {
    let samples = (0..<80).map { sample($0, y: 300) }
    let result = evaluate(phase(.idle, samples, expected: 100))
    #expect(reasons(result) == [.insufficientSamples(observed: 80, expected: 100)])
    #expect(evaluate(phase(.idle, [], expected: 100)).failures.map(\.reason).contains(.noSamples))
  }

  @Test func coverageCountsFramesNotSamples() {
    // Two samples per frame (two commits) in only 80 of 100 frames: still a dead probe.
    let samples = (0..<160).map { sample($0, y: 300) }
    let record = ProbePhaseRecord(
      stepIndex: 0, kind: .idle, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 100,
      coveredFrames: 80, samples: samples)
    let result = evaluate(record)
    #expect(reasons(result) == [.insufficientSamples(observed: 80, expected: 100)])
    #expect(result.coveredFrames == 80)
    #expect(result.sampleCount == 160)
  }

  @Test func secondaryAnchorIsCheckedWhenTagged() {
    let samples = (0..<30).map {
      sample(
        $0, y: 300, secondary: AnchorObservation(rowID: TimelineRowID("mid"), minY: $0 < 10 ? 500 : 503, height: 80))
    }
    let checked = evaluate(phase(.resolves, samples, secondary: true))
    #expect(checked.failures.map(\.anchor).allSatisfy { $0 == "secondary" })
    #expect(!checked.passed)
    #expect(evaluate(phase(.resolves, samples, secondary: false)).passed)
  }

  @Test func dynamicTypeKeepsRowAndOffset() {
    let held = (0..<30).map { sample($0, y: 300.5) }
    #expect(evaluate(phase(.dynamicType, held)).passed)
    let moved = (0..<30).map { sample($0, y: $0 < 10 ? 300 : 340, height: $0 < 10 ? 120 : 150) }
    #expect(!evaluate(phase(.dynamicType, moved)).passed)
  }
}

struct DeviationEvaluatorScrollTests {
  @Test func scriptedScrollFollowingIntendedDeltasPasses() {
    var y = 400.0
    let samples = (0..<60).map { index -> ProbeSample in
      let delta = index == 0 ? 0 : 5.0
      y -= delta
      return sample(index, y: y + 0.3, delta: delta)
    }
    #expect(evaluate(phase(.scriptedScroll, samples)).passed)
  }

  @Test func scriptedScrollRepickAfterPredictedExitPasses() {
    var samples: [ProbeSample] = []
    var y = 150.0
    for index in 0..<40 {
      let delta = index == 0 ? 0 : 10.0
      y -= delta
      // Old anchor (height 120) is predicted out of the viewport once y + 120 <= 100.
      if y + 120 <= 100 {
        samples.append(sample(index, y: y + 300, id: TimelineRowID("next"), delta: delta))
      } else {
        samples.append(sample(index, y: y, delta: delta))
      }
    }
    let result = evaluate(phase(.scriptedScroll, samples))
    #expect(result.passed, "\(result.failures)")
  }

  @Test func scriptedScrollRepickWhilePredictedVisibleFails() {
    let samples = (0..<20).map { index in
      sample(index, y: 400 - Double(index) * 5, id: TimelineRowID(index < 10 ? "a" : "b"), delta: index == 0 ? 0 : 5)
    }
    #expect(reasons(evaluate(phase(.scriptedScroll, samples))) == [.illegalRepick])
  }

  @Test func observedExitDuringScrollWhilePredictedVisibleFails() {
    let samples = (0..<20).map { index in
      // Intended: 5 pt per frame. Observed: the anchor jumps far above the viewport at frame 10.
      sample(index, y: index == 10 ? -200 : 400 - Double(index) * 5, delta: index == 0 ? 0 : 5)
    }
    let result = evaluate(phase(.scriptedScroll, samples))
    #expect(reasons(result).contains(.observedExitWhilePredictedVisible))
    #expect(!result.passed)
  }

  @Test func dragWithFingerLockPasses() {
    // The content follows from the first finger move (no slop lag).
    let samples = (0..<60).map { index -> ProbeSample in
      let finger = index == 0 ? 600 : 590 - Double(index) * 4
      return sample(index, y: finger - 250 + (index.isMultiple(of: 3) ? 0.5 : 0), finger: finger)
    }
    let result = evaluate(phase(.drag, samples))
    #expect(result.passed, "\(result.failures)")
  }

  @Test func dragLaggingByTouchSlopPasses() {
    // The finger moves 8 pt (slop) before the content starts; the content then lags by 8 pt for the rest
    // of the drag, which is still a constant finger lock.
    let samples = (0..<60).map { index -> ProbeSample in
      let finger = 600 - Double(index) * 4
      return sample(index, y: index < 3 ? 350 : finger - 250 + 8, finger: finger)
    }
    let result = evaluate(phase(.drag, samples))
    #expect(result.passed, "\(result.failures)")
    #expect(result.maxDeviation < 1e-9)
  }

  @Test func dragJumpBeforeContentFollowsFails() {
    // A 30 pt layout jump (in the finger direction) while the finger moved 2 pt is not the start of scrolling.
    let samples = (0..<30).map { index -> ProbeSample in
      let finger = 600 - Double(index) * 2
      return sample(index, y: index < 2 ? 350 : finger - 250 - 26, finger: finger)
    }
    let result = evaluate(phase(.drag, samples))
    #expect(reasons(result).contains(.deviationExceeded(points: 28)))
  }

  @Test func dragWhereContentNeverFollowsFails() {
    let samples = (0..<30).map { sample($0, y: 350, finger: 600 - Double($0) * 4) }
    #expect(reasons(evaluate(phase(.drag, samples))) == [.contentDidNotFollowFinger])
  }

  @Test func dragWithAnchorSlippingFails() {
    let samples = (0..<60).map { index -> ProbeSample in
      let finger = 600 - Double(index) * 4
      return sample(index, y: finger - 250 + (index > 30 ? 3 : 0), finger: finger)
    }
    #expect(reasons(evaluate(phase(.drag, samples))).contains(.deviationExceeded(points: 3)))
  }

  @Test func dragWithoutFingerFails() {
    let samples = (0..<10).map { sample($0, y: 300 - Double($0), finger: $0 == 5 ? nil : 500 - Double($0)) }
    #expect(reasons(evaluate(phase(.drag, samples))) == [.missingFinger])
  }

  @Test func decelerationWithCorrectDecayPasses() {
    let positions = flingPositions(start: 500, initial: -30, frames: 240)
    let samples = positions.enumerated().map { sample($0.offset, y: $0.element) }
    let result = evaluate(phase(.fling, samples, decay: 0.998))
    #expect(result.passed, "\(result.failures)")
  }

  @Test func decelerationKilledFails() {
    var positions = flingPositions(start: 500, initial: -30, frames: 240)
    for index in 40..<positions.count { positions[index] = positions[39] }
    let result = evaluate(phase(.fling, positions.enumerated().map { sample($0.offset, y: $0.element) }, decay: 0.998))
    #expect(reasons(result).contains(.momentumKilled))
  }

  @Test func decelerationCutShortFails() {
    let positions = flingPositions(start: 500, initial: -30, frames: 30)
    let result = evaluate(phase(.fling, positions.enumerated().map { sample($0.offset, y: $0.element) }, decay: 0.998))
    #expect(reasons(result) == [.decelerationDidNotFinish])
  }

  @Test func decelerationWithUncompensatedGrowthFails() {
    var positions = flingPositions(start: 500, initial: -30, frames: 240)
    for index in 50..<positions.count { positions[index] += 40 }
    let result = evaluate(phase(.fling, positions.enumerated().map { sample($0.offset, y: $0.element) }, decay: 0.998))
    #expect(!result.passed)
  }

  @Test func decayCalibrationRecoversFactorAndSkipsGrowthFrames() {
    var positions = flingPositions(start: 500, initial: -30, frames: 120, decay: 0.997)
    var samples = positions.enumerated().map { sample($0.offset, y: $0.element) }
    positions[60] += 50
    samples[60] = ProbeSample(
      timestamp: 60 * frame, topAnchor: AnchorObservation(rowID: anchorID, minY: positions[60], height: 120),
      heightChangeApplied: true)
    let calibrated = DecayCalibration.calibrate(samples: samples)
    #expect(calibrated.map { abs($0 - 0.997) < 0.0001 } == true)
  }

  @Test func relaunchRestoreAtSavedPositionPasses() {
    let samples = (0..<30).map { sample($0, y: $0 < 5 ? nil : 250.4) }
    #expect(evaluate(phase(.relaunchRestore, samples, saved: 250)).passed)
  }

  @Test func relaunchRestoreThatFirstAppearsWrongFails() {
    let samples = (0..<30).map { sample($0, y: $0 < 5 ? nil : ($0 == 5 ? 270 : 250)) }
    let result = evaluate(phase(.relaunchRestore, samples, saved: 250))
    #expect(reasons(result).contains(.restoreAppearedAtWrongPosition(points: 20)))
  }

  @Test func relaunchRestoreThatNeverAppearsFails() {
    let samples = (0..<30).map { sample($0, y: nil) }
    #expect(reasons(evaluate(phase(.relaunchRestore, samples, saved: 250))) == [.anchorNeverAppeared])
  }

  @Test func reportSummaryNamesTheSeedOnEveryLine() {
    let report = DeviationEvaluator().evaluate(
      seed: 7, phases: [phase(.idle, (0..<10).map { sample($0, y: $0 == 3 ? 305 : 300) })])
    #expect(!report.passed)
    #expect(report.summary.split(separator: "\n").allSatisfy { $0.contains("seed 7") })
  }
}

struct AnchorPickerTests {
  @Test func picksFirstRowAtOrBelowRuler() {
    let rows = [
      RowFrame(rowID: TimelineRowID("a"), minY: 50, height: 100),
      RowFrame(rowID: TimelineRowID("b"), minY: 150, height: 100),
      RowFrame(rowID: TimelineRowID("c"), minY: 250, height: 100),
    ]
    let picked = AnchorPicker.topAnchor(rows: rows, rulerY: 120)
    #expect(picked?.frame.rowID == TimelineRowID("b"))
    #expect(picked?.offset == 30)
  }

  @Test func fallsBackToRowContainingRuler() {
    let rows = [RowFrame(rowID: TimelineRowID("tall"), minY: 0, height: 2_000)]
    let picked = AnchorPicker.topAnchor(rows: rows, rulerY: 120)
    #expect(picked?.frame.rowID == TimelineRowID("tall"))
    #expect(picked?.offset == -120)
  }
}
