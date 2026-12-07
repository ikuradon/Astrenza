import Foundation
import Testing

@testable import TimelineSpikeKit

/// Replays of the G1c review (B1-B4). Each must fail or be inconclusive, never pass; the controls next
/// to them must still pass.
struct G1cReplayTests {
  // MARK: B1 touch-down boundary

  /// The pinned top anchor's store index at sample 0 of a gesture.
  private func anchorIndex(_ built: TestGesture.Built) -> Int {
    let first = TestList.samples(built.frames, scroll: true)[0]
    return first.topAnchor.map { TestList.order(of: $0.rowID) } ?? -1
  }

  /// B1: a delivered drag; pre-touch anchor at its clean position; a batch tagged `carry` commits before
  /// sample 0; the anchor's observed height grows `growth` pt on sample 0 and every row is displaced
  /// `shift` pt from sample 0 on. The finger has not begun the pan in sample 0.
  private func touchDownReplay(carry: Int?, growth: Double, shift: Double, preTouch: Bool = true) -> ProbePhaseResult {
    let clean = TestGesture(lift: false).build()
    var built = clean
    let anchor = anchorIndex(clean)
    for index in built.frames.indices {
      built.frames[index].heights[anchor] += growth
      built.frames[index].shift += shift
    }
    var record = TestList.record(
      .drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture, preTouch: false)
    if preTouch {
      record.preTouchSample = TestList.preTouchSample(before: TestList.samples(clean.frames, scroll: true)[0])
    }
    record.commitsSinceChangeBeforeStart = carry
    return TestList.evaluate(record)
  }

  @Test func reviewReplayTouchDownBoundaryNeverPasses() {
    for shift in [-5.0, 5] {
      // The review's replay: carry 4 (the pre-touch commit is in the batch's window), 2 pt growth on
      // sample 0, 5 pt displacement. It passed at 0.0 pt.
      let replay = touchDownReplay(carry: 4, growth: 2, shift: shift)
      #expect(replay.verdict == .inconclusive, "\(shift) pt: \(replay.failures)")
      #expect(replay.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)))
      // The batch farther back: the observed growth between the pre-touch commit and sample 0 opens a
      // window on sample 0 (cross-check), so sample 0 does not seed the drag.
      let farther = touchDownReplay(carry: 5, growth: 2, shift: shift)
      #expect(farther.verdict != .passed, "\(shift) pt, carry 5")
      #expect(farther.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)))
      #expect(farther.inconclusiveReasons.contains(.unattributedHeightChange))
      // Isolation: no growth, carry 5: the displacement is judged against the pre-touch commit.
      #expect(touchDownReplay(carry: 5, growth: 0, shift: shift).verdict == .failed, "\(shift) pt judged")
      // No pre-touch reference at all: the first sample cannot seed the drag.
      let missing = touchDownReplay(carry: nil, growth: 0, shift: shift, preTouch: false)
      #expect(missing.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)), "\(shift) pt, no reference")
    }
    #expect(touchDownReplay(carry: 5, growth: 0, shift: 0).passed, "clean drag with a batch long before")
    #expect(touchDownReplay(carry: nil, growth: 0, shift: 0).passed, "clean drag")
  }

  /// B1: a pan that already began in sample 0 leaves the first sample without a still reference.
  @Test func firstSampleInsideThePanIsInconclusive() {
    let built = TestGesture(lift: false).build()
    var record = TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture)
    record.gesture?.panBeganFrame = built.frames.indices.first
    let result = TestList.evaluate(record)
    #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.firstSample)), "\(result.inconclusive)")
  }

  // MARK: B2 scripted handoff

  /// B2: 3x geometry, ruler 100, viewport to 280. The old row starts at y=105 (height 30), the incoming
  /// row below it is 200 pt tall. -10 pt is requested per sample. At sample 4 the old row starts at 65 and
  /// the incoming row is visible at 95. At sample 5 the old row starts at `oldAt5` and grows to
  /// `oldHeight5`; the incoming row lands at `incomingAt5` (85 when exact) and then follows normally.
  private func scriptedHandoff(
    oldAt5: Double, oldHeight5: Double, incomingAt5: Double, tagged: Bool, incomingSeenBefore: Bool = true
  ) -> ProbePhaseResult {
    let viewport = ProbeViewport(minY: 100, maxY: 280)
    let old = TimelineRowID("r001")
    let incoming = TimelineRowID("r002")
    let next = TimelineRowID("r003")
    func row(_ id: TimelineRowID, _ y: Double, _ height: Double, _ order: Int) -> RowObservation {
      RowObservation(
        rowID: id, minY: y, height: height, order: order, visible: viewport.isVisible(minY: y, height: height))
    }
    let orders = [RowOrder(rowID: old, order: 1), RowOrder(rowID: incoming, order: 2)]
    var samples: [ProbeSample] = []
    for index in 0..<8 {
      let delta = index == 0 ? 0.0 : 10
      let changed = index == 5 && tagged
      var oldY = 105 - 10 * Double(index)
      var oldHeight = 30.0
      var incomingY = oldY + 30
      if index >= 5 {
        oldY = oldAt5 - 10 * Double(index - 5)
        oldHeight = oldHeight5
        incomingY = incomingAt5 - 10 * Double(index - 5)
      }
      var rows = [row(old, oldY, oldHeight, 1), row(next, incomingY + 200, 100, 3)]
      if index != 4 || incomingSeenBefore { rows.append(row(incoming, incomingY, 200, 2)) }
      let anchor =
        index >= 5
        ? AnchorObservation(rowID: incoming, minY: incomingY, height: 200)
        : AnchorObservation(rowID: old, minY: oldY, height: oldHeight)
      samples.append(
        ProbeSample(
          timestamp: Double(index) / 60, topAnchor: anchor, intendedScrollDelta: delta, heightChangeApplied: changed,
          frame: index, rows: rows, changedRows: changed ? [old] : [], changedOrders: changed ? [1] : [],
          anchorOrders: index >= 5 ? orders : [orders[0]]))
    }
    let record = ProbePhaseRecord(
      stepIndex: 5, kind: .scriptedScroll, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 8,
      samples: samples)
    return TestList.evaluate(record)
  }

  @Test func reviewReplayScriptedHandoffSplitNeverPasses() {
    // Controls: exact, and a 2/3 pt error carried consistently by both rows.
    #expect(scriptedHandoff(oldAt5: 55, oldHeight5: 30, incomingAt5: 85, tagged: false).passed)
    let consistent = scriptedHandoff(oldAt5: 55 + 2.0 / 3, oldHeight5: 30, incomingAt5: 85 + 2.0 / 3, tagged: false)
    #expect(consistent.passed, "\(consistent.failures)")
    // The review's replay: the old row 2/3 pt off and grown 2/3 pt, the incoming row at 86 1/3 (1 1/3 pt
    // from the scroll script). It passed at 2/3 pt, with and without a batch tag.
    for tagged in [false, true] {
      for sign in [-1.0, 1.0] {
        let result = scriptedHandoff(
          oldAt5: 55 + sign * 2.0 / 3, oldHeight5: 30 + 2.0 / 3, incomingAt5: 85 + sign * 4.0 / 3, tagged: tagged)
        #expect(result.verdict == .failed, "sign \(sign) tagged \(tagged): max \(result.maxDeviation)")
        #expect(result.failures.contains { $0.anchor == "incoming" && $0.sampleIndex == 5 })
      }
    }
  }

  /// B2: on changed geometry without an independent incoming reference the handoff is inconclusive.
  @Test func scriptedHandoffWithoutIncomingReferenceOnChangedGeometryIsInconclusive() {
    for tagged in [false, true] {
      let result = scriptedHandoff(
        oldAt5: 55, oldHeight5: 30 + 2.0 / 3, incomingAt5: 85, tagged: tagged, incomingSeenBefore: false)
      #expect(result.verdict != .passed, "tagged \(tagged)")
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.handoff)), "tagged \(tagged)")
    }
    // Rigid content, nothing changed: the outgoing row is the reference.
    #expect(
      scriptedHandoff(oldAt5: 55, oldHeight5: 30, incomingAt5: 85, tagged: false, incomingSeenBefore: false).passed)
  }

  // MARK: B3 stall right after an observed presentation change

  /// B3: the standard 60 Hz 3x fling (decay 0.998). A batch is tagged on sample 40 for the row directly
  /// above the anchor; the row presents +2 pt on sample 43, compensated -2 pt so the held post stays on
  /// its trajectory. With `hold`, the content then holds for sample 44 and catches up on 45. `lateMs`
  /// delays sample 44's timestamp (a late callback on the stalled frame, G1d).
  private func stallAfterPresentation(hold: Bool, change: Bool = true, lateMs: Double = 0) -> (ProbePhaseResult, Int) {
    var built = TestGesture().build()
    let samples = TestList.samples(built.frames, scroll: true)
    let grown = (samples[43].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    if change {
      built.frames[40].changed = [grown]
      for index in 43..<built.frames.count {
        built.frames[index].heights[grown] += 2
        built.frames[index].shift -= 2
      }
    }
    if hold { built.frames[44].top = built.frames[43].top }
    var presented = TestList.samples(built.frames, scroll: true)
    presented[44].timestamp += lateMs / 1_000
    let record = TestList.record(
      .fling, presented, gesture: built.gesture, liftIndex: built.liftIndex, decay: 0.998)
    return (TestList.evaluate(record), grown)
  }

  @Test func reviewReplayStallAfterObservedPresentationNeverPasses() {
    let (control, grown) = stallAfterPresentation(hold: false)
    #expect(control.passed, "no stall: \(control.failures) \(control.inconclusive)")
    let observed = TestList.samples(TestGesture().build().frames, scroll: true)[43].rows.contains {
      $0.rowID == TestList.id(grown)
    }
    #expect(observed, "the grown row is on screen")
    #expect(control.observedChanges.contains(43), "\(control.observedChanges)")
    let (replay, _) = stallAfterPresentation(hold: true)
    #expect(replay.stalledSamples.contains(44), "\(replay.stalledSamples)")
    #expect(replay.unexcusedStalls == [44], "\(replay.unexcusedStalls)")
    #expect(replay.verdict == .failed, "max \(replay.maxDeviation)")
    #expect(replay.failures.contains { $0.sampleIndex == 44 })
    // A stall without a presentation change before it is still excused (a runner hitch).
    let (runner, _) = stallAfterPresentation(hold: true, change: false)
    #expect(runner.stalledSamples.contains(44) && runner.unexcusedStalls.isEmpty)
    #expect(runner.passed, "\(runner.failures)")
  }

  /// G1d: the same stall on a late callback (+9 ms on sample 44, no frame missing). The late window must
  /// not excuse it: it fails on the trajectory, and no reported unexcused stall is among the excused
  /// samples. The late frame without the stall is right after the change: under the post-change rule
  /// (G1e) it is judged on the trajectory at its own timestamp, and its content, drawn for the nominal
  /// time, lags by about 9 ms of motion (3 pt): it fails. Before G1e it was excused.
  @Test func reviewReplayLateStallAfterObservedPresentationNeverPasses() {
    let (replay, _) = stallAfterPresentation(hold: true, lateMs: 9)
    #expect(replay.unexcusedStalls == [44], "\(replay.unexcusedStalls)")
    #expect(!replay.excusedSamples.contains(44), "\(replay.excusedSamples)")
    #expect(replay.verdict == .failed, "max \(replay.maxDeviation)")
    #expect(replay.failures.contains { $0.sampleIndex == 44 }, "\(replay.failures)")
    #expect(Set(replay.excusedSamples).isDisjoint(with: replay.unexcusedStalls))
    let (late, _) = stallAfterPresentation(hold: false, lateMs: 9)
    #expect(late.unexcusedStalls.isEmpty)
    #expect(late.verdict == .failed, "late frame off the trajectory after a change: \(late.failures)")
    #expect(late.failures.contains { $0.sampleIndex == 44 }, "\(late.failures)")
  }

  /// B3: the stall predictor ignores motion in mutation windows and at observed changes. Slow clean
  /// motion (0.1 pt per sample) predicts no stall even though the three intervals right before the sample
  /// lie in a window and jump.
  @Test func stallPredictorUsesUncontaminatedMotion() {
    let count = 30
    var positions: [Double?] = (0..<count).map { 500 - 0.1 * Double($0) }
    positions[25] = 503
    positions[26] = 497
    positions[27] = 503
    positions[28] = 503
    let samples = (0..<count).map { index -> ProbeSample in
      ProbeSample(
        timestamp: Double(index) / 60, topAnchor: nil, heightChangeApplied: index == 25, frame: index,
        changedRows: index == 25 ? [TimelineRowID("r001")] : [])
    }
    let record = ProbePhaseRecord(
      stepIndex: 7, kind: .fling, checksSecondaryAnchor: false, viewport: TestList.viewport, expectedFrames: count,
      samples: samples)
    let windows = MutationWindows(record: record, crossCheckGeometry: true)
    let chain = AnchorChain(
      positions: positions, links: [.start] + Array(repeating: .anchor, count: count - 1),
      heights: Array(repeating: 100, count: count))
    #expect(windows.any(in: 25...28))
    #expect(!FlingJudge.stalledSamples(samples: samples, chain: chain, from: 1, windows: windows).contains(28))
    // Fast clean motion before the window: a held sample is a stall.
    var fast = positions
    for index in 0..<25 { fast[index] = 700 - 6 * Double(index) }
    fast[25] = 550
    fast[26] = 544
    fast[27] = 538
    fast[28] = 538
    #expect(
      FlingJudge.stalledSamples(samples: samples, chain: chain.with(positions: fast), from: 1, windows: windows)
        .contains(28))
  }

  // MARK: B4 restore against the contemporaneous ruler

  private func restore(ruler: Double?, rowAt y: Double, offset: Double? = 20) -> ProbePhaseResult {
    let id = TimelineRowID("r010")
    let viewport = ProbeViewport(minY: 100, maxY: 800)
    let samples = (0..<20).map { index -> ProbeSample in
      let shown = index >= 3
      return ProbeSample(
        timestamp: Double(index) / 60, topAnchor: AnchorObservation(rowID: id, minY: shown ? y : nil, height: 120),
        frame: index,
        rows: shown ? [RowObservation(rowID: id, minY: y, height: 120, order: 10, visible: true)] : [],
        rulerY: shown ? ruler : nil, listViewport: shown ? ruler.map { ProbeViewport(minY: $0, maxY: 800) } : nil)
    }
    var record = ProbePhaseRecord(
      stepIndex: 13, kind: .relaunchRestore, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 20,
      samples: samples, savedAnchorMinY: 120)
    record.savedAnchorOffset = offset
    return TestList.evaluate(record)
  }

  @Test func reviewReplayRestoreAgainstTheContemporaneousRuler() {
    // Same ruler: 1.0 pt off is within the threshold.
    #expect(restore(ruler: 100, rowAt: 121).passed)
    // The review's replay: the new ruler is 99 2/3 (a setup check with 0.5 pt passed it); the row at 121
    // is 1 1/3 pt from the new ruler plus the saved offset.
    let replay = restore(ruler: 99 + 2.0 / 3, rowAt: 121)
    #expect(replay.verdict == .failed, "max \(replay.maxDeviation)")
    #expect(replay.reasons.contains { if case .restoreAppearedAtWrongPosition = $0 { true } else { false } })
    // Exactly at the new ruler plus the offset: passes.
    #expect(restore(ruler: 99 + 2.0 / 3, rowAt: 119 + 2.0 / 3).passed)
    // Shown before the list reported its ruler: inconclusive.
    #expect(restore(ruler: nil, rowAt: 120).inconclusiveReasons.contains(.restoreRulerUnknown))
    // Records without a saved offset keep the absolute position.
    #expect(restore(ruler: nil, rowAt: 120, offset: nil).passed)
  }
}

extension AnchorChain {
  func with(positions: [Double?]) -> AnchorChain {
    var chain = self
    chain.positions = positions
    return chain
  }
}
