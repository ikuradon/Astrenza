import Foundation
import Testing

@testable import TimelineSpikeKit

/// A late UIKit pan begin (`LatePanBegin`, decision 0002 gate tooling): inconclusive only when touches were
/// delivered, frames were on time, no batch applied and no row moved between the touch-down and the pan begin,
/// and the content follows from the pan begin on. Anything else stays `contentDidNotFollowFinger`.
struct LatePanBeginTests {
  /// The PR #11 run-1 shape: the pan began 7 frames after the finger passed the hysteresis.
  static let delay = 7

  static func drag(
    _ change: (inout [ProbeSample]) -> Void = { _ in }, gesture adjust: (inout GestureRecord) -> Void = { _ in },
    preTouch: Bool = true, record edit: (inout ProbePhaseRecord) -> Void = { _ in }
  ) -> ProbePhaseResult {
    TestList.evaluate(record(change, gesture: adjust, preTouch: preTouch, record: edit))
  }

  static func record(
    _ change: (inout [ProbeSample]) -> Void = { _ in }, gesture adjust: (inout GestureRecord) -> Void = { _ in },
    preTouch: Bool = true, record edit: (inout ProbePhaseRecord) -> Void = { _ in }
  ) -> ProbePhaseRecord {
    var built = TestGesture(lift: false, panDelayFrames: delay).build()
    var samples = TestList.samples(built.frames, scroll: true)
    change(&samples)  // never sample 0, whose rows the commit before the touch-down repeats
    adjust(&built.gesture)
    var record = TestList.record(.drag, samples, gesture: built.gesture, preTouch: preTouch)
    edit(&record)
    return record
  }

  /// Index of the sample the pan began in.
  static var panIndex: Int {
    TestGesture(lift: false, panDelayFrames: delay).build().gesture.panBeganFrame ?? 0
  }

  @Test func qualifyingLatePanIsInconclusive() {
    let result = Self.drag()
    #expect(result.failures.isEmpty, "\(result.failures)")
    #expect(result.inconclusiveReasons == [.latePanBegin(delayFrames: Self.delay)])
    #expect(result.verdict == .inconclusive)
  }

  @Test func qualifyingLatePanInAFlingIsInconclusive() {
    let built = TestGesture(panDelayFrames: Self.delay).build()
    let result = TestList.evaluate(
      TestList.record(
        .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex))
    #expect(result.failures.isEmpty, "\(result.failures)")
    #expect(result.inconclusiveReasons == [.latePanBegin(delayFrames: Self.delay)], "\(result.inconclusive)")
  }

  @Test func onTimePanStillPasses() {
    let built = TestGesture(lift: false).build()
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
  }

  /// Each broken condition keeps the failure.
  static func expectFailure(_ result: ProbePhaseResult, _ comment: Comment) {
    #expect(result.verdict == .failed, comment)
    #expect(result.reasons.contains(.contentDidNotFollowFinger), comment)
    #expect(!result.inconclusiveReasons.contains { if case .latePanBegin = $0 { true } else { false } }, comment)
  }

  @Test func batchBeforeThePanFails() {
    let pan = Self.panIndex
    Self.expectFailure(
      Self.drag { samples in
        samples[pan - 2].appliedRequests = [41]
      }, "applied request")
    // A tagged layout change of a row far off screen (no visible movement) in the pan's own sample.
    Self.expectFailure(
      Self.drag { samples in
        samples[pan].changedRows = [TestList.id(100)]
        samples[pan].heightChangeApplied = true
      }, "tagged batch")
  }

  /// Finding 1 (gatepan-r1): any store batch, content-only ones included, from the commit before the
  /// touch-down through the pan's sample.
  @Test func contentOnlyBatchBeforeThePanFails() {
    let pan = Self.panIndex
    Self.expectFailure(Self.drag { samples in samples[pan - 2].batchApplied = true }, "content-only batch")
    Self.expectFailure(Self.drag { samples in samples[pan].batchApplied = true }, "batch in the pan's sample")
    Self.expectFailure(
      Self.drag(record: { $0.preTouchSample?.batchApplied = true }), "batch in the commit before the touch-down")
    Self.expectFailure(
      Self.drag(record: { $0.lastBatchFrameBeforeStart = $0.preTouchSample?.frame }), "batch frame before start")
    // A batch one update before the commit before the touch-down is outside the window.
    let earlier = Self.drag(record: { $0.lastBatchFrameBeforeStart = ($0.preTouchSample?.frame ?? 0) - 1 })
    #expect(earlier.inconclusiveReasons == [.latePanBegin(delayFrames: Self.delay)], "\(earlier.failures)")
    // A batch after the pan's sample does not matter.
    let after = Self.drag { samples in samples[pan + 1].batchApplied = true }
    #expect(after.inconclusiveReasons == [.latePanBegin(delayFrames: Self.delay)], "\(after.failures)")
  }

  /// A report from before batches were logged on every sample: unknown is never "no batch".
  @Test func unloggedBatchDecodesAsApplied() throws {
    let sample = try JSONDecoder().decode(ProbeSample.self, from: Data(#"{"timestamp": 1}"#.utf8))
    #expect(sample.batchApplied)
    #expect(!ProbeSample(timestamp: 1, topAnchor: nil).batchApplied)
  }

  /// A batch flag a report did not log (missing or null) in the window still disqualifies a late pan begin.
  @Test(arguments: [false, true])
  func unloggedBatchBeforeThePanStillFails(null: Bool) throws {
    let pan = Self.panIndex
    let unlogged = try ProbeSample.unlogged(Self.record().samples[pan - 2], null: null)
    #expect(unlogged.batchApplied && !unlogged.batchLogged)
    Self.expectFailure(Self.drag { samples in samples[pan - 2] = unlogged }, "unlogged batch")
  }

  @Test func rowMovedOrResizedBeforeThePanFails() {
    let pan = Self.panIndex
    let lastRow = { (sample: ProbeSample) in sample.rows.count - 1 }
    Self.expectFailure(
      Self.drag { samples in
        let index = lastRow(samples[pan - 2])
        let row = samples[pan - 2].rows[index]
        samples[pan - 2].rows[index] = RowObservation(
          rowID: row.rowID, minY: row.minY + 5, height: row.height, order: row.order, visible: row.visible)
      }, "row moved")
    Self.expectFailure(
      Self.drag { samples in
        for at in (pan - 2)..<samples.count {
          let index = lastRow(samples[at])
          let row = samples[at].rows[index]
          samples[at].rows[index] = RowObservation(
            rowID: row.rowID, minY: row.minY, height: row.height + 4, order: row.order, visible: row.visible)
        }
      }, "row resized")
    // Resized in the pan's own sample: an observed height change without a batch (its mutation window).
    Self.expectFailure(
      Self.drag { samples in
        for at in pan..<samples.count {
          let index = samples[at].rows.count - 1
          let row = samples[at].rows[index]
          samples[at].rows[index] = RowObservation(
            rowID: row.rowID, minY: row.minY, height: row.height + 4, order: row.order, visible: row.visible)
        }
      }, "row resized in the pan's sample")
  }

  @Test func lateFrameBeforeThePanFails() {
    let pan = Self.panIndex
    Self.expectFailure(
      Self.drag { samples in
        for index in (pan - 3)..<samples.count { samples[index].timestamp += 0.05 }
      }, "late frame")
    // A frame without a sample before the pan (the pan's frame moves with its sample).
    Self.expectFailure(
      Self.drag(
        { samples in
          for index in (pan - 3)..<samples.count { samples[index].frame += 1 }
        }, gesture: { $0.panBeganFrame? += 1 }), "skipped frame")
  }

  /// Finding 3 (gatepan-r1): the commit before the touch-down is one frame and on time before sample 0.
  @Test func lateOrSkippedFrameBeforeTheFirstSampleFails() {
    Self.expectFailure(Self.drag(record: { $0.preTouchSample?.frame -= 4 }), "frames skipped before sample 0")
    Self.expectFailure(Self.drag(record: { $0.preTouchSample?.timestamp -= 0.15 }), "150 ms before sample 0")
  }

  /// Finding 4 (gatepan-r1): the delay is at most `LatePanBegin.maximumDelayFrames` (15 frames, 250 ms at
  /// 60 Hz), and the content follows in at least `minimumFollowSamples` (3) finger-down samples after the pan's.
  @Test func delayCeilingAndFollowSamples() {
    let evaluate = { (gesture: TestGesture, kind: ProbePhaseKind) -> ProbePhaseResult in
      let built = gesture.build()
      return TestList.evaluate(
        TestList.record(
          kind, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex))
    }
    // 120 frames (2 s): failure.
    Self.expectFailure(
      evaluate(TestGesture(movingFrames: 140, lift: false, panDelayFrames: 120), .drag), "120-frame delay")
    // The ceiling is inclusive.
    #expect(
      evaluate(TestGesture(movingFrames: 30, lift: false, panDelayFrames: 15), .drag).inconclusiveReasons == [
        .latePanBegin(delayFrames: 15)
      ])
    Self.expectFailure(evaluate(TestGesture(movingFrames: 30, lift: false, panDelayFrames: 16), .drag), "16 frames")
    // A fling whose pan begins 18 frames into 20 moving frames (one more finger-down sample, then the lift).
    Self.expectFailure(evaluate(TestGesture(movingFrames: 20, panDelayFrames: 18), .fling), "18 into 20 frames")
    // A fling whose pan begins 10 frames late, with 2 finger-down samples after the pan's sample and the
    // deceleration after the lift: samples without a finger never count towards the follow samples.
    Self.expectFailure(
      evaluate(TestGesture(movingFrames: 13, panDelayFrames: 10), .fling), "2 finger-down samples, then the lift")
    // The pan 10 frames late, then 2 or 3 finger-down samples after the pan's sample.
    Self.expectFailure(
      evaluate(TestGesture(movingFrames: 13, lift: false, panDelayFrames: 10), .drag), "2 samples after the pan")
    #expect(
      evaluate(TestGesture(movingFrames: 14, lift: false, panDelayFrames: 10), .drag).inconclusiveReasons == [
        .latePanBegin(delayFrames: 10)
      ])
  }

  /// Finding 5 (gatepan-r1): another inconclusive reason (here a row height change after the pan outside every
  /// mutation window) leaves part of the phase unjudged: the failure stays.
  @Test func otherInconclusiveReasonFails() {
    let pan = Self.panIndex
    let result = Self.drag { samples in
      for at in (pan + 5)..<samples.count {
        let index = samples[at].rows.count - 2  // a row already on screen in the sample before
        let row = samples[at].rows[index]
        samples[at].rows[index] = RowObservation(
          rowID: row.rowID, minY: row.minY, height: row.height + 4, order: row.order, visible: row.visible)
      }
    }
    Self.expectFailure(result, "unattributed height change after the pan")
    #expect(result.inconclusiveReasons.contains(.unattributedHeightChange), "\(result.failures) \(result.inconclusive)")
  }

  /// Finding 2 (gatepan-r1): guards the judge's other checks make redundant in `evaluate`, tested directly.
  @Test func guardsOfTheQualifyingDelay() {
    let windows = { (record: ProbePhaseRecord) in MutationWindows(record: record, crossCheckGeometry: true) }
    let base = Self.record()
    #expect(LatePanBegin.qualifyingDelay(base, windows: windows(base)) == Self.delay)
    var unsampled = base
    unsampled.framesWithoutSample = 1
    #expect(LatePanBegin.qualifyingDelay(unsampled, windows: windows(unsampled)) == nil, "frame without a sample")
    // A layout batch tagged 4 commits before sample 0: its window ends before sample 0 but covers the commit
    // before the touch-down.
    var carried = base
    carried.commitsSinceChangeBeforeStart = 4
    #expect(windows(carried).beforeStartAffected && !windows(carried).any(in: 0...(base.samples.count - 1)))
    #expect(LatePanBegin.qualifyingDelay(carried, windows: windows(carried)) == nil, "batch before the start")
  }

  /// Finding 2 (gatepan-r1): the finger stops when the pan begins and the content never moves; nothing deviates
  /// from the pan-began reference, so only the follow condition catches it.
  @Test func contentStillWithTheFingerHeldAfterThePanFails() {
    var built = TestGesture(lift: false, panDelayFrames: Self.delay).build()
    let pan = Self.panIndex
    for index in pan..<built.frames.count {
      built.frames[index].finger = built.frames[pan].finger
      built.frames[index].top = built.frames[0].top
    }
    let result = TestList.evaluate(
      TestList.record(.drag, TestList.samples(built.frames, scroll: true), gesture: built.gesture))
    Self.expectFailure(result, "content still, finger held")
    #expect(result.reasons == [.contentDidNotFollowFinger])
  }

  @Test func touchesNotDeliveredFails() {
    let pan = Self.panIndex
    Self.expectFailure(Self.drag { samples in samples[pan - 2].touching = false }, "not touching")
    Self.expectFailure(Self.drag({ _ in }, preTouch: false), "no commit before the touch-down")
  }

  @Test func contentNotFollowingFromThePanFails() {
    let pan = Self.panIndex
    let result = Self.drag { samples in
      for index in pan..<(pan + 3) { samples[index] = samples[0].moved(toFrameOf: samples[index]) }
    }
    #expect(result.verdict == .failed)
    #expect(!result.inconclusiveReasons.contains { if case .latePanBegin = $0 { true } else { false } })
  }
}

extension ProbeSample {
  /// This sample's content (rows and anchor) in `other`'s frame (time, finger, frame identity).
  fileprivate func moved(toFrameOf other: ProbeSample) -> ProbeSample {
    var copy = self
    copy.timestamp = other.timestamp
    copy.frame = other.frame
    copy.fingerY = other.fingerY
    copy.touching = other.touching
    copy.anchorOrders = other.anchorOrders
    return copy
  }
}
