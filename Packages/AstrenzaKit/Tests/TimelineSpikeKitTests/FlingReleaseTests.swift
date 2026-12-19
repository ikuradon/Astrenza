import Foundation
import Testing

@testable import TimelineSpikeKit

/// The fling's release (`DeviationEvaluator.resolveOnset`, `FlingWalker`) on the local gate's seed 15 fling
/// (`Tests/Fixtures/RecordedTraces`): UIKit applied its release a few milliseconds into the first deceleration
/// frame, so the first step fell short of the fit while every row moved with the post. The walk goes on from
/// the speed fitted from UIKit's first frames, never from that step; a jump of the post, alone or with the whole
/// list, still fails.
struct FlingReleaseTests {
  static let name = "fling passed: release a few milliseconds into the first deceleration frame"

  static func recorded() throws -> ProbePhaseRecord {
    let trace = try #require(try RecordedTraces.load().first { $0.name == name })
    return trace.record
  }

  static func evaluate(_ record: ProbePhaseRecord, evaluator: DeviationEvaluator = DeviationEvaluator())
    -> ProbePhaseResult
  {
    evaluator.evaluate(seed: 15, phase: record)
  }

  /// `record` with the row pinned at sample `start` alone moved by `points` from there on (its marker in the
  /// rows, and in the top anchor while it is pinned), or every row with it when `wholeList`, through sample `end`
  /// (the last when `nil`).
  static func shifted(
    _ record: ProbePhaseRecord, by points: Double, from start: Int, through end: Int? = nil, wholeList: Bool = false
  ) -> ProbePhaseRecord {
    var samples = record.samples
    let post = samples[start].topAnchor?.rowID
    for index in start...(end ?? samples.count - 1) {
      var sample = samples[index]
      sample.rows = sample.rows.map { row in
        guard wholeList || row.rowID == post else { return row }
        return RowObservation(
          rowID: row.rowID, minY: row.minY + points, height: row.height, order: row.order, visible: row.visible)
      }
      if let anchor = sample.topAnchor, let minY = anchor.minY, wholeList || anchor.rowID == post {
        sample.topAnchor = AnchorObservation(
          rowID: anchor.rowID, minY: minY + points, height: anchor.height, hiddenByClipping: anchor.hiddenByClipping)
      }
      samples[index] = sample
    }
    var copy = ProbePhaseRecord(
      stepIndex: record.stepIndex, kind: record.kind, checksSecondaryAnchor: record.checksSecondaryAnchor,
      viewport: record.viewport, expectedFrames: record.expectedFrames, coveredFrames: record.coveredFrames,
      samples: samples, savedAnchorMinY: record.savedAnchorMinY, decayPerMillisecond: record.decayPerMillisecond,
      framesWithoutSample: record.framesWithoutSample, gesture: record.gesture, liftIndex: record.liftIndex,
      commitsSinceChangeBeforeStart: record.commitsSinceChangeBeforeStart, preTouchSample: record.preTouchSample)
    copy.savedAnchorOffset = record.savedAnchorOffset
    copy.lastBatchFrameBeforeStart = record.lastBatchFrameBeforeStart
    return copy
  }

  @Test func aReleaseIntoTheFirstFramePasses() throws {
    let record = try Self.recorded()
    let lift = try #require(record.liftIndex)
    #expect(FlingOnset.origin(samples: record.samples, lift: lift) == lift, "the finger moved into the lift sample")
    let result = Self.evaluate(record)
    #expect(result.verdict == .passed, "\(result.failures) \(result.inconclusive)")
    // The first step fell short of the fit by most of the threshold: the case, not a clean onset.
    #expect(try #require(result.onsetResidual) < -0.8)
  }

  /// The post alone jumps by 1.2 pt at the onset, the rows around it do not: whichever step it starts in and
  /// whichever way it goes, the phase fails.
  @Test func aJumpOfThePostAloneAtTheOnsetFails() throws {
    let record = try Self.recorded()
    let origin = try #require(record.liftIndex)
    for start in (origin + 1)...(origin + 3) {
      for points in [1.2, -1.2] {
        let result = Self.evaluate(Self.shifted(record, by: points, from: start))
        #expect(result.verdict == .failed, "\(points) pt from sample \(start)")
      }
    }
  }

  /// A jump of the post alone against the fling, in the first step, by about what UIKit's release left short:
  /// the post then follows a clean decay from the origin, and only the rows around it show that it moved. The
  /// rows check is what fails it.
  @Test func aJumpThatCancelsTheShortFirstStepFailsOnTheRows() throws {
    let record = try Self.recorded()
    let origin = try #require(record.liftIndex)
    let jump = Self.shifted(record, by: -1.2, from: origin + 1)
    #expect(Self.evaluate(jump).verdict == .failed)
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesOnsetAgainstRows = false
    let unchecked = Self.evaluate(jump, evaluator: withoutRows)
    #expect(unchecked.verdict == .passed, "\(unchecked.failures) \(unchecked.inconclusive)")
  }

  /// The fault matrix's shifts of the whole list at the first deceleration step (permanent 1.5 pt against the
  /// fling, one commit of 2 pt either way) still fail: the start is not fitted, so the release cannot absorb
  /// them.
  @Test func theFaultMatrixShiftsOfTheWholeListAtTheFirstStepFail() throws {
    let record = try Self.recorded()
    let first = try #require(record.liftIndex) + 1
    let permanent = Self.evaluate(Self.shifted(record, by: 1.5, from: first, wholeList: true))
    #expect(permanent.verdict == .failed)
    for points in [2.0, -2.0] {
      let transient = Self.evaluate(Self.shifted(record, by: points, from: first, through: first, wholeList: true))
      #expect(transient.verdict == .failed, "one commit of \(points) pt")
    }
  }
}
