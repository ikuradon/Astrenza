import Foundation
import Testing

@testable import TimelineSpikeKit

/// The rows of a fling against each other (`DeviationEvaluator.judgeRelativeMotion`) on the recorded flings of
/// `FlingReleaseTests`: every two rows seen once in consecutive samples (on screen or in the cells just off it) keep
/// their gap within 1 pt over their run, across every handoff of the pin, and the deceleration model judges only what
/// the list did together
/// (`DeviationEvaluator.listMotion`). A pair is the same two rows throughout: a move one frame before a handoff
/// counts with the move at it, and two posts that each moved less than the threshold never add up.
struct FlingRelativeMotionTests {
  typealias Trace = FlingReleaseTests

  /// The first handoff after the lift and the rows around it: the outgoing post, pinned in the sample before it, and
  /// the incoming post, pinned at it.
  struct Handoff {
    let index: Int
    let outgoing: TimelineRowID
    let incoming: TimelineRowID

    init(_ record: ProbePhaseRecord) throws {
      let first = try Trace.firstHandoff(record)
      index = first.index
      incoming = first.incoming
      outgoing = try #require(record.samples[first.index - 1].topAnchor?.rowID)
    }
  }

  /// Whether `result` fails at `sample` by `points` (to 1e-6) on the rows against each other.
  static func failsOnTheRows(_ result: ProbePhaseResult, at sample: Int, by points: Double) -> Bool {
    result.failures.contains { $0.anchor == "rows" } && Trace.fails(result, at: sample, by: points)
  }

  /// The outgoing post has left the screen in the sample before the handoff (the rule that hands it over), and it is
  /// still observed there, in a cell just off screen.
  static func outgoingIsOffScreen(_ record: ProbePhaseRecord, _ handoff: Handoff) -> Bool {
    record.samples[handoff.index - 1].uniqueRow(handoff.outgoing)?.visible == false
  }

  /// The incoming post moves 2/3 pt against the list one frame before the handoff and another 2/3 pt at it, or one
  /// frame after it: 4/3 pt against the rows beside it, which fails where the second move lands. Without the check
  /// of the rows against each other the list's motion is clean, and the phase passes.
  @Test func anIncomingPostThatMovesFromTheFrameBeforeTheHandoffFails() throws {
    let record = try Trace.recorded()
    let handoff = try Handoff(record)
    #expect(Self.outgoingIsOffScreen(record, handoff))
    for second in [handoff.index, handoff.index + 1] {
      let jump = Trace.shifted(record) { sample, row in
        guard row == handoff.incoming else { return 0 }
        return (sample >= handoff.index - 1 ? 2.0 / 3 : 0) + (sample >= second ? 2.0 / 3 : 0)
      }
      let result = Trace.evaluate(jump)
      #expect(result.verdict == .failed)
      #expect(Self.failsOnTheRows(result, at: second, by: 4.0 / 3), "\(second): \(result.failures)")
      var withoutRows = DeviationEvaluator()
      withoutRows.judgesRelativeMotion = false
      let unchecked = Trace.evaluate(jump, evaluator: withoutRows)
      #expect(unchecked.verdict == .passed, "\(unchecked.failures) \(unchecked.inconclusive)")
    }
  }

  /// One frame before the handoff the incoming post moves 2/3 pt one way and every other row but the outgoing post
  /// 2/3 pt the other: 4/3 pt within the list in that frame.
  @Test func aSplitOfTheListOneFrameBeforeTheHandoffFails() throws {
    let record = try Trace.recorded()
    let handoff = try Handoff(record)
    let split = Trace.shifted(record) { sample, row in
      guard sample >= handoff.index - 1, row != handoff.outgoing else { return 0 }
      return row == handoff.incoming ? 2.0 / 3 : -2.0 / 3
    }
    let result = Trace.evaluate(split)
    #expect(result.verdict == .failed)
    #expect(Self.failsOnTheRows(result, at: handoff.index - 1, by: 4.0 / 3), "\(result.failures)")
  }

  /// From the handoff on, every row but the outgoing post, which stays just off screen, moves 1/3 pt further each
  /// frame up to 4/3 pt: the list on screen moves as one, by 1/3 pt a frame, which the model passes, while the gap to
  /// the post it handed over changes by 4/3 pt.
  @Test func theListDriftingAwayFromThePostJustOffScreenFails() throws {
    let record = try Trace.recorded()
    let handoff = try Handoff(record)
    #expect(Self.outgoingIsOffScreen(record, handoff))
    #expect((handoff.index...(handoff.index + 3)).allSatisfy { record.samples[$0].uniqueRow(handoff.outgoing) != nil })
    let drift = Trace.shifted(record) { sample, row in
      guard sample >= handoff.index, row != handoff.outgoing else { return 0 }
      return Double(min(sample - handoff.index + 1, 4)) / 3
    }
    let result = Trace.evaluate(drift)
    #expect(result.verdict == .failed)
    #expect(Self.failsOnTheRows(result, at: handoff.index + 3, by: 4.0 / 3), "\(result.failures)")
    #expect(result.failures.allSatisfy { $0.anchor == "rows" }, "\(result.failures)")
  }

  /// The outgoing post moves 2/3 pt in the frame before the handoff and the incoming post 2/3 pt at it: no row moves
  /// more than 2/3 pt against another, so the phase passes. Stitching the two posts' moves into one history would
  /// report a 4/3 pt jump that no row made.
  @Test func twoPostsThatEachMoveLessThanTheThresholdPass() throws {
    let record = try Trace.recorded(Trace.handoff)
    let handoff = try Handoff(record)
    #expect(Self.outgoingIsOffScreen(record, handoff))
    let moved = Trace.shifted(record) { sample, row in
      (row == handoff.outgoing && sample >= handoff.index - 1) || (row == handoff.incoming && sample >= handoff.index)
        ? 2.0 / 3 : 0
    }
    let result = Trace.evaluate(moved)
    #expect(result.verdict == .passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.maxDeviation < 1)
  }

  /// The post pinned at the lift, brought by a handoff before it, moves 1/3 pt in the lift sample and 4/3 pt from the
  /// second step on: 4/3 pt against the rows beside it.
  @Test func aPostBroughtByAHandoffBeforeTheLiftIsJudgedAgainstTheRows() throws {
    let record = try Trace.recorded()
    let lift = try #require(record.liftIndex)
    let post = try #require(record.samples[lift].topAnchor?.rowID)
    #expect(record.samples[0].topAnchor?.rowID != post, "the pin was handed over before the lift")
    let jump = Trace.shifted(record) { sample, row in
      guard row == post else { return 0 }
      return sample == lift ? 1.0 / 3 : sample >= lift + 2 ? 4.0 / 3 : 0
    }
    let result = Trace.evaluate(jump)
    #expect(result.verdict == .failed)
    #expect(Self.failsOnTheRows(result, at: lift + 2, by: 4.0 / 3), "\(result.failures)")
  }

  /// The whole list moves 4/3 pt against the fling from the first deceleration step on: no row moves against another,
  /// and the model fails the list's motion frame to frame (it has no release's shape).
  @Test func aShiftOfTheWholeListAgainstTheFlingFailsOnTheModel() throws {
    let record = try Trace.recorded(Trace.clean)
    let lift = try #require(record.liftIndex)
    let start = try #require(record.samples[lift].topAnchor?.minY)
    let later = try #require(record.samples[lift + 3].topAnchor?.minY)
    let against = (later < start ? 1.0 : -1.0) * 4.0 / 3
    let result = Trace.evaluate(try Trace.shifted(record, by: against, from: lift + 1, wholeList: true))
    #expect(result.verdict == .failed)
    #expect(result.failures.allSatisfy { $0.anchor == "top" }, "\(result.failures)")
  }
}
