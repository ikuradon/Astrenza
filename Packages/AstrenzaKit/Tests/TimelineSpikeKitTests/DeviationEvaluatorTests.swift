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

/// Anchor rule R6 (decision 0002): the row containing the ruler is the anchor while strictly more than half of it
/// is visible (of its own height, or of the visible area's height); otherwise the next visible row; the
/// containing row when no later row is visible. Viewport here: ruler at 120, bottom at 720 (600 pt).
struct AnchorPickerTests {
  static let viewport = ProbeViewport(minY: 120, maxY: 720)

  static func pick(_ rows: [RowFrame]) -> (frame: RowFrame, offset: Double)? {
    AnchorPicker.topAnchor(rows: rows, viewport: viewport)
  }

  static func row(_ id: String, _ minY: Double, _ height: Double) -> RowFrame {
    RowFrame(rowID: TimelineRowID(id), minY: minY, height: height)
  }

  @Test func picksFirstRowAtOrBelowRulerWithoutAContainingRow() {
    let picked = Self.pick([Self.row("a", 20, 100), Self.row("b", 150, 100), Self.row("c", 250, 100)])
    #expect(picked?.frame.rowID == TimelineRowID("b"))
    #expect(picked?.offset == 30)
  }

  /// A tall post fills the screen with a 1 pt sliver of the next row visible: the tall post is the anchor
  /// (its visible part, 599 pt, is more than half of the visible area).
  @Test func tallPostWithASliverOfTheNextRowIsTheAnchor() {
    let picked = Self.pick([Self.row("tall", -1_120, 1_839), Self.row("next", 719, 200)])
    #expect(picked?.frame.rowID == TimelineRowID("tall"))
    #expect(picked?.offset == -1_240)
  }

  /// The top row scrolled almost past (2 pt of it left below the ruler): the next row is the anchor.
  @Test func topRowScrolledAlmostPastHandsTheAnchorToTheNextRow() {
    let picked = Self.pick([Self.row("top", -78, 200), Self.row("next", 122, 150), Self.row("after", 272, 150)])
    #expect(picked?.frame.rowID == TimelineRowID("next"))
    #expect(picked?.offset == 2)
  }

  /// A short top row with more than half of its own height below the ruler is the anchor.
  @Test func shortTopRowMoreThanHalfVisibleIsTheAnchor() {
    let picked = Self.pick([Self.row("short", 60, 121), Self.row("next", 181, 150)])
    #expect(picked?.frame.rowID == TimelineRowID("short"))
    #expect(picked?.offset == -60)
  }

  /// Exactly half visible is not more than half, on each criterion.
  @Test func exactlyHalfVisibleIsNotEnough() {
    // Own height: 60 of 120 pt below the ruler, far less than half of the visible area.
    let ownHalf = Self.pick([Self.row("top", 60, 120), Self.row("next", 180, 150)])
    #expect(ownHalf?.frame.rowID == TimelineRowID("next"))
    // Visible area: 300 of 600 pt shown of a 1000 pt row (30 % of its own height).
    let areaHalf = Self.pick([Self.row("tall", -580, 1_000), Self.row("next", 420, 400)])
    #expect(areaHalf?.frame.rowID == TimelineRowID("next"))
    // A hair more than half on either criterion keeps the containing row.
    #expect(Self.pick([Self.row("top", 60.5, 120), Self.row("next", 180.5, 150)])?.frame.rowID == TimelineRowID("top"))
    #expect(
      Self.pick([Self.row("tall", -579.5, 1_000), Self.row("next", 420.5, 400)])?.frame.rowID == TimelineRowID("tall"))
  }

  /// Exactly half with float noise (the container picks in content coordinates at a large offset, the probe in
  /// window coordinates): within the visibility tolerance, half is half on either side, on each criterion, so
  /// both pick the next row; more than the tolerance over half keeps the containing row.
  @Test(arguments: [-1e-9, 1e-9, -1e-6, 1e-6, -0.009, 0.009])
  func noisyExactlyHalfIsNotEnoughInEitherCoordinateSpace(noise: Double) {
    // Window coordinates (ruler 120) and content coordinates near the end of a 10 000-row list.
    for shift in [0, 1_602_998.333_333_333_3 - 120] {
      let area = ProbeViewport(minY: 120 + shift, maxY: 720 + shift)
      let ownHalf = AnchorPicker.topAnchor(
        rows: [Self.row("top", 60 + shift + noise, 120), Self.row("next", 180 + shift + noise, 150)], viewport: area)
      #expect(ownHalf?.frame.rowID == TimelineRowID("next"), "own half, shift \(shift)")
      let areaHalf = AnchorPicker.topAnchor(
        rows: [Self.row("tall", -580 + shift + noise, 1_000), Self.row("next", 420 + shift + noise, 400)],
        viewport: area)
      #expect(areaHalf?.frame.rowID == TimelineRowID("next"), "visible-area half, shift \(shift)")
    }
    let over = ProbeViewport.visibilityTolerance * 2
    #expect(
      Self.pick([Self.row("top", 60 + over, 120), Self.row("next", 180 + over, 150)])?.frame.rowID
        == TimelineRowID("top"))
  }

  /// A row less than half visible stays the anchor when no later row is visible: none follows it, or the next
  /// one starts at the bottom of the visible area.
  @Test func containingRowStaysWhenNoLaterRowIsVisible() {
    // 130 pt shown of 2250 pt, in a 880 pt area: not more than half on either criterion.
    let area = ProbeViewport(minY: 120, maxY: 1_000)
    let tall = Self.row("tall", -2_000, 2_250)
    #expect(AnchorPicker.topAnchor(rows: [tall], viewport: area)?.frame.rowID == TimelineRowID("tall"))
    #expect(
      AnchorPicker.topAnchor(rows: [tall, Self.row("next", 250, 100)], viewport: area)?.frame.rowID
        == TimelineRowID("next"))
    // 40 pt shown of 140 pt in a 180 pt area; the next row starts at the bottom edge (not visible).
    let short = ProbeViewport(minY: 120, maxY: 300)
    let rows = [Self.row("top", 20, 140), Self.row("hidden", 300, 100)]
    #expect(AnchorPicker.topAnchor(rows: rows, viewport: short)?.frame.rowID == TimelineRowID("top"))
    #expect(AnchorPicker.topAnchor(rows: rows, viewport: short)?.offset == -100)
  }

  /// Measured (seed 12): a row placed at offset 0 reported minY 115.99999999988358 with the ruler at 116.
  /// Within the tolerance a row at the ruler is the anchor, and the row above, which ends at the ruler
  /// within the same noise, does not contain it.
  @Test func rowAtTheRulerWithConversionNoiseIsTheTopAnchor() {
    let viewport = ProbeViewport(minY: 116, maxY: 800)
    let rows = [
      RowFrame(rowID: TimelineRowID("z"), minY: -34.00000000011642, height: 150.00000000000003),
      RowFrame(rowID: TimelineRowID("a"), minY: 115.99999999988358, height: 150),
      RowFrame(rowID: TimelineRowID("b"), minY: 265.99999999988358, height: 400),
    ]
    #expect(AnchorPicker.topAnchor(rows: rows, viewport: viewport)?.frame.rowID == TimelineRowID("a"))
    let below = [
      RowFrame(rowID: TimelineRowID("z"), minY: -33.99999999988358, height: 150),
      RowFrame(rowID: TimelineRowID("a"), minY: 116.00000000011642, height: 150),
    ]
    #expect(AnchorPicker.topAnchor(rows: below, viewport: viewport)?.frame.rowID == TimelineRowID("a"))
    let mid = [RowFrame(rowID: TimelineRowID("m"), minY: 457.99999999988358, height: 100)]
    #expect(AnchorPicker.midAnchor(rows: mid, viewport: viewport)?.rowID == TimelineRowID("m"))
  }

  /// The probe's and the evaluator's handoff successor (`AnchorHandoff.successor`) is the R6 anchor among the
  /// visible rows: the tall post with a sliver of the next row, and the next row after a top row scrolled almost
  /// past.
  @Test func handoffSuccessorIsTheR6Anchor() {
    func sample(_ rows: [RowFrame]) -> ProbeSample {
      ProbeSample(
        timestamp: 0, topAnchor: nil,
        rows: rows.enumerated().map { index, row in
          RowObservation(
            rowID: row.rowID, minY: row.minY, height: row.height, order: index,
            visible: Self.viewport.isVisible(minY: row.minY, height: row.height))
        })
    }
    let tall = sample([Self.row("gone", -1_300, 180), Self.row("tall", -1_120, 1_839), Self.row("next", 719, 200)])
    #expect(AnchorHandoff.successor(in: tall, viewport: Self.viewport) == TimelineRowID("tall"))
    let past = sample([Self.row("top", -78, 200), Self.row("next", 122, 150), Self.row("after", 272, 150)])
    #expect(AnchorHandoff.successor(in: past, viewport: Self.viewport) == TimelineRowID("next"))
  }

  /// The earlier rule's fallback: a row containing the ruler that fills the visible area is the anchor.
  @Test func rowFillingTheViewportIsTheAnchor() {
    let picked = Self.pick([Self.row("tall", 0, 2_000)])
    #expect(picked?.frame.rowID == TimelineRowID("tall"))
    #expect(picked?.offset == -120)
  }
}
