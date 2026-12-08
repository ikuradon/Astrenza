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
    preTouch: Bool = true
  ) -> ProbePhaseResult {
    var built = TestGesture(lift: false, panDelayFrames: delay).build()
    var samples = TestList.samples(built.frames, scroll: true)
    change(&samples)  // never sample 0, whose rows the commit before the touch-down repeats
    adjust(&built.gesture)
    return TestList.evaluate(TestList.record(.drag, samples, gesture: built.gesture, preTouch: preTouch))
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
