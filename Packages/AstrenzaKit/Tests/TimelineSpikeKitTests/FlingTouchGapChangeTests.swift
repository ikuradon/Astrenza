import Foundation
import Testing

@testable import TimelineSpikeKit

/// A touch gap before the lift together with a layout change at the lift or a chain that breaks there
/// (`DeviationEvaluator.resolveOnset`): the phase stays inconclusive at its onset, the touch gap is named, and the
/// rest of the deceleration is still judged.
struct FlingTouchGapChangeTests {
  private func evaluate(_ built: TestGesture.Built) -> ProbePhaseResult {
    TestList.evaluate(
      TestList.record(
        .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
        decay: nil))
  }

  /// A fling with a touch skipped `offset` frames before the lift and a layout change tagged at `tagged` frames
  /// after it.
  private func gapped(offset: Int, tagged: Int) -> TestGesture.Built {
    var built = TestGesture().build()
    let gap = built.lift - offset
    built.frames[gap].finger = built.frames[gap - 1].finger
    built.frames[gap].top = built.frames[gap - 1].top
    built.frames[built.lift + tagged].changed = [2]
    return built
  }

  /// A layout change at the lift leaves no finger-locked reference there, so the onset stays inconclusive with
  /// both reasons; nothing is judged against the lift.
  @Test func aChangeAtTheLiftAfterATouchGapIsInconclusive() {
    for offset in [2, 3] {
      let result = evaluate(gapped(offset: offset, tagged: 0))
      #expect(result.verdict == .inconclusive, "gap at lift-\(offset): \(result.failures)")
      #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
      #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.liftSample)), "gap at lift-\(offset)")
    }
  }

  /// A jump of the whole list long after the lift fails, whether the change is tagged at the lift or in the
  /// sample after it: the walk seeds at the first clean pair after the change.
  @Test func aLaterJumpAfterATouchGapAndAChangeAtTheLiftFails() {
    for offset in [2, 3] {
      for tagged in [0, 1] {
        for lasting in [false, true] {
          var built = gapped(offset: offset, tagged: tagged)
          let jump = built.lift + 20
          for index in jump..<(lasting ? built.frames.count : jump + 1) { built.frames[index].shift = 2 }
          let result = evaluate(built)
          let label = "gap at lift-\(offset), change at lift+\(tagged), \(lasting ? "lasting" : "one-commit") 2 pt"
          #expect(result.verdict == .failed, "\(label)")
          #expect(result.failures.contains { $0.sampleIndex == jump }, "\(label): \(result.failures)")
          #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "\(label)")
        }
      }
    }
  }

  /// A fling with a touch gap whose pinned post loses its marker in the lift sample, which presents a layout
  /// change (no bridge), and the whole list `jump` points off in the sample `20` after the lift.
  private func brokenAtTheLift(offset: Int, jump: Double) throws -> ProbePhaseResult {
    var built = gapped(offset: offset, tagged: 0)
    built.frames[built.lift].changed = [40]
    built.frames[built.lift + 20].shift = jump
    var samples = TestList.samples(built.frames, scroll: true)
    let lift = built.lift
    let pinned = try #require(samples[lift].topAnchor?.rowID)
    samples[lift].rows.removeAll { $0.rowID == pinned }
    samples[lift].topAnchor = AnchorObservation(rowID: pinned, minY: nil, height: 0)
    return TestList.evaluate(
      TestList.record(.fling, samples, gesture: built.gesture, liftIndex: built.liftIndex, decay: nil))
  }

  /// The touch gap comes from the finger record alone, so it is named even when the chain breaks at the lift
  /// and the onset is unresolved.
  @Test func aTouchGapIsNamedWhenTheChainBreaksAtTheLift() throws {
    for offset in [2, 3] {
      let result = try brokenAtTheLift(offset: offset, jump: 0)
      #expect(result.verdict == .inconclusive, "gap at lift-\(offset): \(result.failures)")
      #expect(result.inconclusiveReasons.contains(.unresolvedOnset), "gap at lift-\(offset)")
      #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
    }
  }

  /// With the chain broken at the lift the walk still seeds at the first clean pair once the chain recovers, so a
  /// later jump of the whole list fails.
  @Test func aLaterJumpFailsWhenTheChainBreaksAtTheLift() throws {
    for offset in [2, 3] {
      let result = try brokenAtTheLift(offset: offset, jump: 2)
      #expect(result.verdict == .failed, "gap at lift-\(offset): \(result.inconclusive)")
      #expect(result.inconclusiveReasons.contains(.unresolvedOnset), "gap at lift-\(offset)")
      #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift), "gap at lift-\(offset)")
    }
  }

  /// The recorded fling with a touch gap (the CI trace that fails at sample 60) with a layout change tagged at
  /// its lift: it keeps its failure.
  @Test func theRecordedGappedFlingWithAChangeAtTheLiftKeepsItsFailure() throws {
    let name = "fling failed: on-time stall after compensated off-screen growth mid-deceleration"
    let record = try FlingReleaseTests.recorded(name)
    let lift = try #require(record.liftIndex)
    let tagged = FlingReleaseTests.edited(record) { samples in
      let last = samples[lift].rows[samples[lift].rows.count - 1]
      samples[lift].batchApplied = true
      samples[lift].heightChangeApplied = true
      samples[lift].changedRows = [last.rowID]
      samples[lift].changedOrders = last.order.map { [$0] } ?? []
    }
    let result = FlingReleaseTests.evaluate(tagged)
    #expect(result.verdict == .failed, "\(result.inconclusive)")
    #expect(result.failures.contains { $0.sampleIndex == 60 }, "\(result.failures)")
    #expect(result.inconclusiveReasons.contains(.touchGapBeforeLift))
    #expect(result.inconclusiveReasons.contains(.mutationOverlaps(.liftSample)))
  }
}
