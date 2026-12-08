import Foundation
import Testing

@testable import TimelineSpikeKit

private typealias Frame = TestList.Frame

/// Scripted scroll through the contract: `delta` per frame, rows of `heights`, optional jump.
private func scripted(
  frames count: Int = 80, delta: Double = 9, heights: [Double] = Array(repeating: 100, count: 60),
  jump: (at: Int, points: Double)? = nil
) -> [Frame] {
  (0..<count).map { index in
    let travelled = Double(index) * delta
    let shift = jump.map { index >= $0.at ? $0.points : 0 } ?? 0
    return Frame(
      time: Double(index) * TestList.frameSeconds, top: -300 - travelled, heights: heights,
      delta: index == 0 ? 0 : delta, shift: shift)
  }
}

struct ScriptedScrollTests {
  @Test func secondaryAnchorWhenATallTopAnchorFillsTheViewport() {
    // Measured: top anchor 624 pt tall at 309 in a 116...840 viewport; the row above is partly visible,
    // the row below starts under the viewport.
    let viewport = ProbeViewport(minY: 116, maxY: 840)
    let above = RowFrame(rowID: TimelineRowID("above"), minY: -100, height: 409)
    let top = RowFrame(rowID: TimelineRowID("top"), minY: 309, height: 624)
    let below = RowFrame(rowID: TimelineRowID("below"), minY: 933, height: 100)
    let secondary = AnchorPicker.secondaryAnchor(rows: [above, top, below], viewport: viewport, excluding: top.rowID)
    #expect(secondary?.rowID == above.rowID)
    #expect(AnchorPicker.secondaryAnchor(rows: [top], viewport: viewport, excluding: top.rowID) == nil)
  }

  @Test func visibilityAbsorbsGeometryNoiseAtTheViewportEdge() {
    let viewport = ProbeViewport(minY: 116, maxY: 840)
    // Bottom edge at 115.99999999985 (measured on a real fling) and within the tolerance: not visible.
    #expect(!viewport.isVisible(minY: 15.99999999985, height: 100))
    #expect(!viewport.isVisible(minY: 16.005, height: 100))
    #expect(!viewport.isVisible(minY: 839.995, height: 100))
    #expect(viewport.isVisible(minY: 16.02, height: 100))
    #expect(viewport.isVisible(minY: 839.98, height: 100))
  }

  @Test func anchorLeavingAtTheViewportEdgeWithGeometryNoisePasses() {
    // Smooth -0.33 pt/frame motion; the anchor's bottom edge lands on 99.99999999985 against the
    // viewport top at 100, then leaves: no exit while predicted visible, and the handoff is bridged.
    let edge = 360
    let frames = (0..<(edge + 30)).map { index in
      Frame(
        time: Double(index) * TestList.frameSeconds, top: -100 - 1.5e-10 + 0.33 * Double(edge - index),
        heights: Array(repeating: 100, count: 20), delta: index == 0 ? 0 : 0.33)
    }
    let samples = TestList.samples(frames, scroll: true)
    #expect(samples[edge].topAnchor?.rowID == TestList.id(1))
    #expect(samples[edge].topAnchor.flatMap(\.minY).map { abs($0 + 1.5e-10) < 1e-12 } == true)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(!result.handoffs.isEmpty)
  }

  @Test func scrollWithHandoffsPasses() {
    let samples = TestList.samples(scripted(), scroll: true)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.handoffs.count >= 3)
    #expect(result.maxDeviation < 1e-9)
  }

  @Test func jumpOnHandoffFrameFails() {
    // A 5 pt jump that starts exactly on a handoff frame persists afterwards: judged through the bridge.
    let clean = TestList.samples(scripted(), scroll: true)
    let handoff = TestList.evaluate(TestList.record(.scriptedScroll, clean)).handoffs[1]
    let samples = TestList.samples(scripted(jump: (handoff, 5)), scroll: true)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.deviationExceeded(points: 5)))
    #expect(result.failures.first?.sampleIndex == handoff)
  }

  /// Review replay (F1): viewport from 0, pinned row A 100 pt high at -84 then -94, row B at +6 on the
  /// second frame; the next 10 pt scroll should put A at -104 and B at -4. A 5 pt jump puts B at +1 on
  /// the re-pick frame and at -9 after the next 10 pt scroll.
  @Test func reviewReplayJumpOnRepickFrameFails() {
    let viewport = ProbeViewport(minY: 0, maxY: 700)
    let first = TimelineRowID("a")
    let second = TimelineRowID("b")
    func row(_ id: TimelineRowID, _ y: Double, _ order: Int) -> RowObservation {
      RowObservation(rowID: id, minY: y, height: 100, order: order, visible: viewport.isVisible(minY: y, height: 100))
    }
    let orders = [RowOrder(rowID: first, order: 1), RowOrder(rowID: second, order: 2)]
    func make(old: Bool) -> [ProbeSample] {
      [
        ProbeSample(
          timestamp: 0, topAnchor: AnchorObservation(rowID: first, minY: -84, height: 100), frame: 0,
          rows: [row(first, -84, 1), row(second, 16, 2)], anchorOrders: orders),
        ProbeSample(
          timestamp: 1.0 / 60, topAnchor: AnchorObservation(rowID: first, minY: -94, height: 100),
          intendedScrollDelta: 10,
          frame: 1, rows: [row(first, -94, 1), row(second, 6, 2)], anchorOrders: orders),
        ProbeSample(
          timestamp: 2.0 / 60, topAnchor: AnchorObservation(rowID: second, minY: 1, height: 100),
          intendedScrollDelta: 10,
          frame: 2, rows: (old ? [row(first, -99, 1)] : []) + [row(second, 1, 2)], anchorOrders: orders),
        ProbeSample(
          timestamp: 3.0 / 60, topAnchor: AnchorObservation(rowID: second, minY: -9, height: 100),
          intendedScrollDelta: 10,
          frame: 3, rows: [row(second, -9, 2)], anchorOrders: orders),
      ]
    }
    for old in [true, false] {
      let record = ProbePhaseRecord(
        stepIndex: 0, kind: .scriptedScroll, checksSecondaryAnchor: false, viewport: viewport, expectedFrames: 4,
        samples: make(old: old))
      let result = TestList.evaluate(record)
      #expect(result.verdict == .failed)
      #expect(result.reasons.contains(.deviationExceeded(points: 5)), "\(result.failures)")
    }
  }

  @Test func handoffWithoutBridgeIsInconclusive() {
    // The old anchor and every other row vanish from one frame to the next (no row seen in both).
    var samples = TestList.samples(scripted(), scroll: true)
    let handoff = TestList.evaluate(TestList.record(.scriptedScroll, samples)).handoffs[0]
    let old = samples[handoff - 1].topAnchor?.rowID
    samples[handoff - 1].rows.removeAll { $0.rowID != old }
    samples[handoff].rows.removeAll { $0.rowID == old }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons == [.handoffWithoutBridge])
  }

  @Test func bridgeAcrossAHeightChangeIsNotUsed() throws {
    // The only bridge has a row between it and the old anchor that changed height in that frame.
    var samples = TestList.samples(scripted(), scroll: true)
    let handoff = TestList.evaluate(TestList.record(.scriptedScroll, samples)).handoffs[0]
    let old = try #require(samples[handoff - 1].topAnchor).rowID
    let oldOrder = TestList.order(of: old)
    let current = samples[handoff]
    // Keep only rows two below the old anchor in both frames, and mark the row in between as changed.
    let keep = { (row: RowObservation) in row.order == oldOrder + 2 || row.rowID == current.topAnchor?.rowID }
    samples[handoff - 1].rows = samples[handoff - 1].rows.filter { $0.rowID == old || $0.order == oldOrder + 2 }
    samples[handoff].rows = current.rows.filter(keep).filter { $0.order != oldOrder + 1 }
    samples[handoff].changedOrders = [oldOrder + 1]
    samples[handoff].changedRows = [TestList.id(oldOrder + 1)]
    samples[handoff].topAnchor = samples[handoff].rows.first.map {
      AnchorObservation(rowID: $0.rowID, minY: $0.minY, height: $0.height)
    }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.inconclusiveReasons.contains(.handoffWithoutBridge))
    #expect(!result.passed)
  }

  @Test func repickWhileOldAnchorVisibleFails() throws {
    var samples = TestList.samples(scripted(frames: 20), scroll: true)
    let other = try #require(samples[10].rows.first { $0.rowID != samples[10].topAnchor?.rowID && $0.visible })
    samples[10].topAnchor = AnchorObservation(rowID: other.rowID, minY: other.minY, height: other.height)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.illegalRepick))
  }

  @Test func anchorVanishingWhileItShouldBeVisibleFails() throws {
    var samples = TestList.samples(scripted(frames: 20), scroll: true)
    let anchor = try #require(samples[10].topAnchor).rowID
    samples[10].rows.removeAll { $0.rowID == anchor }
    samples[10].topAnchor = .missing(anchor)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.observedExitWhilePredictedVisible))
  }

  @Test func scrollNotHonouredFails() {
    var frames = scripted(frames: 30)
    for index in 15..<30 { frames[index].top = frames[14].top }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, TestList.samples(frames, scroll: true)))
    #expect(result.verdict == .failed)
  }
}

struct DragTests {
  @Test func realDragPasses() {
    let built = TestGesture(lift: false).build()
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.maxDeviation < 1e-9)
  }

  @Test func lockFrameMatchingThePanBeganReferencePasses() throws {
    // The other measured behaviour: the pan began late and the content follows from where it began.
    var built = TestGesture(lift: false).build()
    let began = try #require(built.gesture.panBeganFrame)
    let panFinger = try #require(built.frames[began].finger)
    built.gesture.panBeganFingerY = panFinger
    for index in began..<built.frames.count {
      built.frames[index].top = TestList.aligned(
        TestGesture().startTop + (built.frames[index].finger ?? 0) - panFinger)
    }
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    #expect(result.passed, "\(result.failures)")
  }

  private func reviewReplay(gesture: GestureRecord?) -> ProbePhaseResult {
    let fingers = [300.0, 295, 285, 275]
    let anchors = [120.0, 120, 115, 105]
    let id = TimelineRowID("r000")
    let samples = fingers.indices.map { index in
      ProbeSample(
        timestamp: Double(index) / 60, topAnchor: AnchorObservation(rowID: id, minY: anchors[index], height: 100),
        fingerY: fingers[index], heightChangeApplied: index == 2, frame: index, touching: true,
        rows: [RowObservation(rowID: id, minY: anchors[index], height: 100, order: 0, visible: true)],
        changedRows: index == 2 ? [TimelineRowID("r005")] : [], changedOrders: index == 2 ? [5] : [])
    }
    return TestList.evaluate(TestList.record(.drag, samples, gesture: gesture))
  }

  /// Review replay (F6): finger [300, 295, 285, 275], anchor [120, 120, 115, 105], growth on the lock
  /// frame, where the independent references say the content should have moved -8 pt on that frame (the
  /// layout shifted it +3 pt).
  @Test func reviewReplayGrowthOnLockFrameFails() {
    var gesture = GestureRecord()
    gesture.touchDownFingerY = 303
    gesture.panBegan = true
    gesture.panBeganFingerY = 293
    gesture.panBeganFrame = 2
    let result = reviewReplay(gesture: gesture)
    #expect(result.verdict == .failed)
    #expect(result.maxDeviationExceeded > 2.99)
  }

  @Test func reviewReplayWithoutIndependentReferenceNeverPasses() {
    // No gesture record: nothing independent says the gesture reached the list.
    #expect(reviewReplay(gesture: nil).verdict != .passed)
    // References disagree on the lock frame (hysteresis says -5, pan-began says 0): the growth there cannot
    // be judged frame by frame.
    var gesture = GestureRecord()
    gesture.touchDownFingerY = 300
    gesture.panBegan = true
    gesture.panBeganFingerY = 285
    gesture.panBeganFrame = 2
    let result = reviewReplay(gesture: gesture)
    #expect(result.verdict != .passed)
    #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.lockFrame)))
  }

  @Test func exactlyFortyPointsWithoutContentMovementFails() {
    let id = TimelineRowID("r000")
    let fingers = [500.0, 490, 480, 470, 460, 460]
    let samples = fingers.indices.map { index in
      ProbeSample(
        timestamp: Double(index) / 60, topAnchor: AnchorObservation(rowID: id, minY: 300, height: 100),
        fingerY: fingers[index], frame: index, touching: true,
        rows: [RowObservation(rowID: id, minY: 300, height: 100, order: 0, visible: true)])
    }
    var gesture = GestureRecord()
    gesture.touchDownFingerY = 500
    let result = TestList.evaluate(TestList.record(.drag, samples, gesture: gesture))
    #expect(result.reasons.contains(.contentDidNotFollowFinger))
  }

  @Test func contentStartingAfterFortyPointsIsNeverAPass() {
    // The content starts following only after the finger travelled 48 pt: the pan began 4 frames after the
    // finger passed the hysteresis. Touches, frames and rows are clean before it, so this is a late pan begin
    // (inconclusive, capped per gate run; `LatePanBeginTests` keeps every unclean variant a failure).
    let built = TestGesture(stillFrames: 1, movingFrames: 12, lift: false).build()
    var frames = built.frames
    var gesture = built.gesture
    gesture.panBeganFrame = 5
    let panFinger = frames[5].finger ?? 0
    gesture.panBeganFingerY = panFinger
    for index in frames.indices {
      frames[index].top = index < 5 ? -2_000 : TestList.aligned(-2_000 + (frames[index].finger ?? 0) - panFinger)
    }
    let result = TestList.evaluate(TestList.record(.drag, TestList.samples(frames, scroll: true), gesture: gesture))
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons == [.latePanBegin(delayFrames: 4)], "\(result.failures) \(result.inconclusive)")
  }

  /// Measured (collection, seed 16): 100 ms without an update after touch-down, then the pan began in
  /// the frame the finger reached 41.3 pt of travel; the content followed from the next frame (travel
  /// since the pan began).
  private func panBeganAfterAGap(followFrom start: Int) -> ProbePhaseResult {
    let fingers = [727.33, 708, 686, 674.33, 662, 649.33, 636.33, 623, 609.67, 596]
    let id = TimelineRowID("r000")
    let samples = fingers.indices.map { index in
      let top = 531.33 + (index >= start ? fingers[index] - 686 : 0)
      return ProbeSample(
        timestamp: index == 0 ? 0 : 0.1 + Double(index - 1) / 60,
        topAnchor: AnchorObservation(rowID: id, minY: top, height: 400),
        fingerY: fingers[index], frame: index, touching: true,
        rows: [RowObservation(rowID: id, minY: top, height: 400, order: 0, visible: true)])
    }
    var gesture = GestureRecord()
    gesture.touchDownFingerY = 727.33
    gesture.panBegan = true
    gesture.panBeganFrame = 2
    gesture.panBeganFingerY = 686
    return TestList.evaluate(TestList.record(.drag, samples, gesture: gesture))
  }

  @Test func panBeganAfterAGapPastTheSlopPasses() {
    let result = panBeganAfterAGap(followFrom: 2)
    #expect(result.passed, "\(result.failures)")
    #expect(panBeganAfterAGap(followFrom: 4).verdict == .failed, "content still after the pan began")
  }

  @Test func gestureNotDeliveredIsInconclusive() {
    var built = TestGesture(lift: false).build()
    built.gesture.panBegan = false
    built.gesture.panBeganFrame = nil
    for index in built.frames.indices { built.frames[index].top = -2_000 }
    // Finger travel stays below the no-follow limit.
    for index in built.frames.indices { built.frames[index].finger = 600 - Double(min(index, 3)) * 5 }
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    #expect(result.verdict == .inconclusive)
    #expect(result.inconclusiveReasons == [.gestureNotDelivered])
  }

  @Test func anchorSlippingDuringDragFails() {
    var built = TestGesture(lift: false).build()
    for index in 15..<built.frames.count { built.frames[index].shift = 3 }
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    #expect(result.reasons.contains(.deviationExceeded(points: 3)))
  }

  @Test func missingFingerFails() {
    let built = TestGesture(lift: false).build()
    var samples = TestList.samples(built.frames, scroll: true)
    samples[8].fingerY = nil
    let result = TestList.evaluate(TestList.record(.drag, samples, gesture: built.gesture))
    #expect(result.reasons.contains(.missingFinger))
  }
}
