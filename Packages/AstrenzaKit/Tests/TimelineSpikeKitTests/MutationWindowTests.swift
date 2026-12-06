import Foundation
import Testing

@testable import TimelineSpikeKit

private func evaluate(_ built: TestGesture.Built) -> ProbePhaseResult {
  TestList.evaluate(
    TestList.record(.fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.lift)
  )
}

/// A mid-fling sample at least 30 samples after the lift whose window holds no handoff of the clean fling.
private func midFlingSample(_ built: TestGesture.Built) -> Int {
  let handoffs = evaluate(built).handoffs
  return ((built.lift + 30)..<(built.frames.count - 8)).first { index in
    !handoffs.contains { $0 >= index && $0 <= index + MutationWindows.trailingSamples }
  } ?? built.lift + 30
}

/// Mutation windows (`MutationWindows`), batch attribution and clip-aware visibility.
struct MutationWindowTests {
  @Test func windowCoversTheTaggedSampleAndTheNextThree() {
    var built = TestGesture().build()
    built.frames[40].changed = [2]
    let record = TestList.record(.fling, TestList.samples(built.frames, scroll: true), liftIndex: built.lift)
    let windows = MutationWindows(record: record, crossCheckGeometry: true)
    #expect((0..<record.samples.count).filter { windows[$0] } == [40, 41, 42, 43])
    var carried = record
    carried.commitsSinceChangeBeforeStart = 1
    let early = MutationWindows(record: carried, crossCheckGeometry: false)
    #expect((0..<5).filter { early[$0] } == [0, 1, 2])
    #expect(early.beforeStartAffected)
  }

  // MARK: Mid-fling

  @Test func compensatedBatchMidFlingPasses() {
    var built = TestGesture().build()
    built.frames[midFlingSample(built)].changed = [2]
    let result = evaluate(built)
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
  }

  /// A batch presented in a later commit of its window (N5): the jump is judged on the trajectory of the
  /// last clean state.
  @Test func batchPresentedLaterInItsWindowFails() {
    for offset in 0...3 {
      var built = TestGesture().build()
      let tagged = midFlingSample(built)
      built.frames[tagged].changed = [2]
      for index in (tagged + offset)..<built.frames.count { built.frames[index].shift = 3 }
      #expect(evaluate(built).verdict == .failed, "presented \(offset) commits after the batch")
    }
  }

  /// An error spread over the window (+0.9 pt, then +1.8 pt for good) passes a frame-to-frame check but
  /// not the trajectory of the clean state.
  @Test func errorSpreadOverAWindowFails() {
    for sign in [-1.0, 1.0] {
      var built = TestGesture().build()
      let tagged = midFlingSample(built)
      built.frames[tagged].changed = [2]
      built.frames[tagged].shift = sign * 0.9
      for index in (tagged + 1)..<built.frames.count { built.frames[index].shift = sign * 1.8 }
      #expect(evaluate(built).verdict == .failed, "sign \(sign)")
    }
  }

  /// A row's observed height changes after its batch's window: the presentation is not where the batch
  /// was tagged (N5), so the interaction cannot be judged (inconclusive), and a jump there still fails.
  @Test func heightChangeOutsideEveryWindowIsUnattributed() {
    var built = TestGesture().build()
    let tagged = midFlingSample(built)
    built.frames[tagged].changed = [30]
    for index in (tagged + 5)..<built.frames.count { built.frames[index].heights[30] = 120 }
    let result = evaluate(built)
    #expect(result.verdict == .inconclusive, "\(result.failures)")
    #expect(result.inconclusiveReasons.contains(.unattributedHeightChange))
  }

  @Test func batchInAHitchWindowOrOnItsExitIsInconclusive() {
    for at in [20, 23] {
      let built = TestGesture().build()
      var times = (0..<151).map { Double($0) * TestList.frameSeconds }
      for index in 20..<times.count { times[index] += TestList.frameSeconds }
      var late = built
      let liftTime = built.frames[built.lift].time
      let top = built.frames[built.lift].top
      for (index, offset) in times.enumerated() where built.lift + index < late.frames.count {
        late.frames[built.lift + index].time = liftTime + offset
        late.frames[built.lift + index].top = TestList.aligned(
          top - 0.72 * FlingJudge.decayShape(elapsedMs: offset * 1_000, decay: 0.998))
      }
      late.frames[built.lift + at].changed = [2]
      let result = evaluate(late)
      #expect(result.verdict == .inconclusive, "batch at lift+\(at): \(result.failures)")
      let expected: MutationOverlap = at == 20 ? .hitchWindow : .windowExit
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(expected)), "\(result.inconclusiveReasons)")
    }
  }

  @Test func handoffInABatchWindowIsInconclusiveInAnInteraction() {
    let clean = TestGesture().build()
    let handoff = evaluate(clean).handoffs[2]
    var built = clean
    built.frames[handoff - 1].changed = [2]
    let result = evaluate(built)
    #expect(result.verdict == .inconclusive, "\(result.failures)")
    #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.handoff)))
  }

  @Test func bridgeIsNotUsedInABatchWindow() {
    // Every row but the old anchor vanishes on the handoff frame except a bridge; in a batch window that
    // bridge is not trusted (rows may have been replaced at the same store distance).
    var samples = TestList.samples(
      (0..<80).map { index in
        TestList.Frame(
          time: Double(index) * TestList.frameSeconds, top: -300 - Double(index) * 9,
          heights: Array(repeating: 100, count: 60), delta: index == 0 ? 0 : 9)
      }, scroll: true)
    let handoff = TestList.evaluate(TestList.record(.scriptedScroll, samples)).handoffs[0]
    let old = samples[handoff - 1].topAnchor?.rowID
    samples[handoff].rows.removeAll { $0.rowID == old }
    #expect(TestList.evaluate(TestList.record(.scriptedScroll, samples)).passed, "bridged outside a window")
    samples[handoff].heightChangeApplied = true
    samples[handoff].changedRows = [TimelineRowID("r000")]
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons.contains(.handoffWithoutBridge))
  }

  @Test func staticBaselineInABatchWindowIsInconclusive() {
    let frames = (0..<30).map { index in
      TestList.Frame(time: Double(index) * TestList.frameSeconds, top: -300, heights: Array(repeating: 100, count: 20))
    }
    var record = TestList.record(.idle, TestList.samples(frames, scroll: false))
    #expect(TestList.evaluate(record).passed)
    record.commitsSinceChangeBeforeStart = 2
    #expect(TestList.evaluate(record).inconclusiveReasons.contains(.mutationOverlaps(.baseline)))
  }

  // MARK: Visibility (N6)

  @Test func visibilityIsIntervalOverlap() {
    let viewport = ProbeViewport(minY: 100, maxY: 800)
    #expect(!viewport.isVisible(minY: 400, height: 0), "zero height")
    #expect(!viewport.isVisible(minY: 400, height: 0.005), "below the tolerance")
    #expect(viewport.isVisible(minY: 400, height: 0.02))
    #expect(viewport.isVisible(minY: 0, height: 2_000), "covers the viewport")
    #expect(!viewport.isVisible(minY: 799.995, height: 100))
  }

  @Test func clippedAnchorIsNotVisibleWhileStatic() {
    let id = TimelineRowID("r000")
    let samples = (0..<10).map { index in
      ProbeSample(
        timestamp: Double(index) / 60,
        topAnchor: AnchorObservation(rowID: id, minY: 300, height: 100, hiddenByClipping: index >= 5), frame: index)
    }
    let result = TestList.evaluate(TestList.record(.idle, samples))
    #expect(result.reasons.contains(.anchorLeftViewport))
  }

  /// A saved marker at the saved position but clipped out of the viewport, while another row is the
  /// only visible content: other content was shown first.
  @Test func restoreOfAClippedSavedRowShowsOtherContentFirst() {
    let saved = TimelineRowID("saved")
    let other = TimelineRowID("other")
    let samples = (0..<10).map { index in
      ProbeSample(
        timestamp: Double(index) / 60,
        topAnchor: AnchorObservation(rowID: saved, minY: 150, height: 100, hiddenByClipping: index < 3), frame: index,
        rows: [RowObservation(rowID: other, minY: 120, height: 300, order: 1, visible: true)])
    }
    let result = TestList.evaluate(TestList.record(.relaunchRestore, samples, saved: 150))
    #expect(result.reasons.contains(.restoreShowedOtherContentFirst), "\(result.failures)")
  }
}
