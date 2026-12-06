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
    #expect(reasons(result) == [.unsampledFrames(missing: 20, expected: 100)])
    #expect(evaluate(phase(.idle, [], expected: 100)).failures.map(\.reason).contains(.noSamples))
  }

  /// Review replay (F3): 99 identical positions for 100 expected frames fail (one frame not sampled).
  @Test func reviewReplayOneUnsampledFrameFails() {
    let samples = (0..<99).map { sample($0, y: 300) }
    let result = evaluate(phase(.idle, samples, expected: 100))
    #expect(reasons(result) == [.unsampledFrames(missing: 1, expected: 100)])
  }

  @Test func displayFrameWithoutSampledCommitFails() {
    let samples = (0..<100).map { sample($0, y: 300) }
    let record = ProbePhaseRecord(
      stepIndex: 0, kind: .idle, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 100,
      samples: samples, framesWithoutSample: 1)
    #expect(reasons(evaluate(record)) == [.unsampledFrames(missing: 1, expected: 101)])
  }

  @Test func coverageCountsFramesNotSamples() {
    // Two samples per frame (two commits) in only 80 of 100 frames: still a dead probe.
    let samples = (0..<160).map { sample($0, y: 300) }
    let record = ProbePhaseRecord(
      stepIndex: 0, kind: .idle, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 100,
      coveredFrames: 80, samples: samples)
    let result = evaluate(record)
    #expect(reasons(result) == [.unsampledFrames(missing: 20, expected: 100)])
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

struct DeviationEvaluatorRestoreTests {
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

  /// Review replay (F4): the first 58 of 60 frames present other timeline content without the saved
  /// row, the last two place it exactly.
  @Test func reviewReplayOtherContentFirstFails() {
    let other = RowObservation(rowID: TimelineRowID("e00001"), minY: 100, height: 120, order: 0, visible: true)
    let samples = (0..<60).map { index -> ProbeSample in
      var sample = sample(index, y: index < 58 ? nil : 250)
      sample.rows = index < 58 ? [other] : []
      return sample
    }
    let result = evaluate(phase(.relaunchRestore, samples, saved: 250))
    #expect(reasons(result).contains(.restoreShowedOtherContentFirst))
    #expect(!result.passed)
  }

  @Test func relaunchRestoreAfterBlankFramesPasses() {
    // A blank (or hidden) timeline first: no row visible in the viewport. Then the saved row in place.
    let saved = RowObservation(rowID: anchorID, minY: 250, height: 120, order: 3, visible: true)
    let samples = (0..<30).map { index -> ProbeSample in
      var sample = sample(index, y: index < 10 ? nil : 250)
      sample.rows = index < 10 ? [] : [saved]
      return sample
    }
    #expect(evaluate(phase(.relaunchRestore, samples, saved: 250)).passed)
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

  /// Measured (seed 12): a row placed at offset 0 reported minY 115.99999999988358 with the ruler at 116.
  @Test func rowAtTheRulerWithConversionNoiseIsTheTopAnchor() {
    let rows = [
      RowFrame(rowID: TimelineRowID("a"), minY: 115.99999999988358, height: 150),
      RowFrame(rowID: TimelineRowID("b"), minY: 265.99999999988358, height: 400),
    ]
    #expect(AnchorPicker.topAnchor(rows: rows, rulerY: 116)?.frame.rowID == TimelineRowID("a"))
    let above = [
      RowFrame(rowID: TimelineRowID("a"), minY: 115.98, height: 150),
      RowFrame(rowID: TimelineRowID("b"), minY: 265.98, height: 400),
    ]
    #expect(AnchorPicker.topAnchor(rows: above, rulerY: 116)?.frame.rowID == TimelineRowID("b"), "beyond the tolerance")
    let viewport = ProbeViewport(minY: 116, maxY: 800)
    let mid = [RowFrame(rowID: TimelineRowID("m"), minY: 457.99999999988358, height: 100)]
    #expect(AnchorPicker.midAnchor(rows: mid, viewport: viewport)?.rowID == TimelineRowID("m"))
  }

  @Test func fallsBackToRowContainingRuler() {
    let rows = [RowFrame(rowID: TimelineRowID("tall"), minY: 0, height: 2_000)]
    let picked = AnchorPicker.topAnchor(rows: rows, rulerY: 120)
    #expect(picked?.frame.rowID == TimelineRowID("tall"))
    #expect(picked?.offset == -120)
  }
}
