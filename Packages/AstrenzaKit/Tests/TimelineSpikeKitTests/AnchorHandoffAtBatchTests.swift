import Foundation
import Testing

@testable import TimelineSpikeKit

/// The handoff at a batch that changes the pinned row's height (`AnchorHandoff.batchSuccessor`): the pinned
/// row has scrolled more than half past the ruler, so R6 names the row below it, and the batch grows the
/// row above the pinned one, the pinned one and the R6 anchor. The container keeps the R6 anchor in place;
/// the probe pins it from the batch's sample on and is judged on it.
struct AnchorHandoffAtBatchTests {
  /// The row the container keeps in place at the batch.
  enum Reference: CaseIterable {
    /// The R6 anchor of the layout before the batch (the container's rule).
    case topAnchor
    /// The pinned row, which R6 no longer names.
    case pinned
    /// The row below the R6 anchor.
    case belowTopAnchor
    /// None: the growth moves every row below the row above the pinned one.
    case uncompensated
  }

  /// Growth of the row above the pinned row, of the pinned row and of the R6 anchor.
  static let growth = (above: 30.0, pinned: 40.0, anchor: 20.0)

  /// The batch, presented at frame `index` and kept after it, with the content moved so `reference` keeps
  /// its place.
  static func applyBatch(to frames: [TestList.Frame], at index: Int, pinned: Int, reference: Reference)
    -> [TestList.Frame]
  {
    let shift: Double =
      switch reference {
      case .topAnchor: -(growth.above + growth.pinned)
      case .pinned: -growth.above
      case .belowTopAnchor: -(growth.above + growth.pinned + growth.anchor)
      case .uncompensated: 0
      }
    var frames = frames
    frames[index].changed = [pinned - 1, pinned, pinned + 1]
    for frame in index..<frames.count {
      frames[frame].heights[pinned - 1] += growth.above
      frames[frame].heights[pinned] += growth.pinned
      frames[frame].heights[pinned + 1] += growth.anchor
      frames[frame].shift += shift
    }
    return frames
  }

  /// The first sample from `start` whose previous sample pins a row R6 no longer names: (the sample, the
  /// pinned row's index).
  static func batchSample(in samples: [ProbeSample], from start: Int) -> (index: Int, pinned: Int)? {
    for index in max(start, 1)..<samples.count {
      let previous = samples[index - 1]
      guard let pinned = previous.topAnchor, pinned.minY != nil, samples[index].topAnchor?.rowID == pinned.rowID,
        let successor = AnchorHandoff.successor(in: previous, viewport: TestList.viewport),
        successor != pinned.rowID, TestList.order(of: pinned.rowID) > 0
      else { continue }
      return (index, TestList.order(of: pinned.rowID))
    }
    return nil
  }

  struct Built {
    var record: ProbePhaseRecord
    /// The batch's sample.
    var index: Int
    /// The pinned row's index before the batch.
    var pinned: Int
  }

  /// A phase built from `frames` with the batch at the first sample from `start` that pins a row R6 no longer
  /// names; checks that the probe followed R6 there when the container did.
  static func phase(
    _ kind: ProbePhaseKind, _ frames: [TestList.Frame], from start: Int, reference: Reference,
    gesture: GestureRecord? = nil, liftIndex: Int? = nil
  ) throws -> Built {
    let batch = try #require(batchSample(in: TestList.samples(frames, scroll: true), from: start))
    let samples = TestList.samples(
      applyBatch(to: frames, at: batch.index, pinned: batch.pinned, reference: reference), scroll: true)
    #expect(samples[batch.index - 1].topAnchor?.rowID == TestList.id(batch.pinned))
    #expect(samples[batch.index].topAnchor?.rowID == TestList.id(batch.pinned + 1))
    return Built(
      record: TestList.record(kind, samples, gesture: gesture, liftIndex: liftIndex), index: batch.index,
      pinned: batch.pinned)
  }

  static func scripted() -> [TestList.Frame] {
    (0..<80).map { index in
      TestList.Frame(
        time: Double(index) * TestList.frameSeconds, top: -300 - Double(index) * 9,
        heights: Array(repeating: 100, count: 60), delta: index == 0 ? 0 : 9)
    }
  }

  // MARK: The rule

  @Test func aScriptedScrollFollowsTheTopAnchorTheContainerKept() throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    let result = TestList.evaluate(built.record)
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.handoffs.contains(built.index))
    #expect(result.batchHandoffs == [built.index])
    #expect(result.illegalHandoffs.isEmpty)
  }

  @Test func aDragFollowsTheTopAnchorTheContainerKept() throws {
    let drag = TestGesture(lift: false, heights: Array(repeating: 150, count: 80)).build()
    let built = try Self.phase(.drag, drag.frames, from: 12, reference: .topAnchor, gesture: drag.gesture)
    let result = TestList.evaluate(built.record)
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.handoffs.contains(built.index))
  }

  /// The case the rule is for: the hold's release grows the pinned row in the fling's last samples.
  @Test func aFlingFollowsTheTopAnchorTheContainerKeptAtTheRelease() throws {
    let fling = TestGesture(heights: Array(repeating: 150, count: 80)).build()
    let built = try Self.phase(
      .fling, fling.frames, from: fling.frames.count - 60, reference: .topAnchor, gesture: fling.gesture,
      liftIndex: fling.liftIndex)
    let result = TestList.evaluate(built.record)
    #expect(result.passed, "\(result.failures) \(result.inconclusive)")
    #expect(result.handoffs.contains(built.index))
  }

  /// Judged on the pinned row instead of the row R6 named, the same correct compensation moves the anchor by
  /// the pinned row's growth.
  @Test func judgingThePinnedRowFailsTheCorrectCompensation() throws {
    var built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    let pinned = TestList.id(built.pinned)
    for index in built.index..<samples.count {
      guard samples[index].topAnchor?.rowID == TestList.id(built.pinned + 1), let row = samples[index].uniqueRow(pinned)
      else { break }
      samples[index].topAnchor = AnchorObservation(rowID: pinned, minY: row.minY, height: row.height)
    }
    built.record = TestList.record(.scriptedScroll, samples)
    let result = TestList.evaluate(built.record)
    #expect(result.maxDeviationExceeded >= Self.growth.pinned - 1)
  }

  // MARK: Mutants that must fail

  /// Compensation against another row than R6's moves the row the probe now judges.
  @Test(arguments: [Reference.pinned, .belowTopAnchor, .uncompensated])
  func compensationAgainstAnotherRowFails(reference: Reference) throws {
    let drag = TestGesture(lift: false, heights: Array(repeating: 150, count: 80)).build()
    let cases = [
      try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: reference).record,
      try Self.phase(.drag, drag.frames, from: 12, reference: reference, gesture: drag.gesture).record,
    ]
    for record in cases {
      let result = TestList.evaluate(record)
      #expect(!result.passed)
      #expect(result.maxDeviationExceeded >= Self.growth.anchor - 1, "\(record.kind) \(result.failures)")
      #expect(!result.reasons.contains(.illegalRepick))
    }
  }

  /// A handoff at the batch to a row R6 did not name (the row below it) is an illegal repick.
  @Test func aHandoffAtTheBatchToAnotherRowFails() throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    let other = TestList.id(built.pinned + 2)
    for index in built.index..<samples.count {
      guard samples[index].topAnchor?.rowID == TestList.id(built.pinned + 1),
        let row = samples[index].uniqueRow(other)
      else { break }
      samples[index].topAnchor = AnchorObservation(rowID: other, minY: row.minY, height: row.height)
    }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.illegalRepick))
  }

  /// Only a batch that changes the pinned row's height hands over early: the same handoff at a batch that
  /// changed only other rows is an illegal repick.
  @Test func aBatchThatLeavesThePinnedRowHandsNothingOver() throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    samples[built.index].changedRows.removeAll { $0 == TestList.id(built.pinned) }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.illegalRepick))
  }

  /// The handoff needs the evidence of a presented batch that changed the pinned row's height: without a
  /// batch presented, without a layout change, or with the pinned row tagged at its unchanged height (a
  /// structural tag), the same handoff is an illegal repick.
  @Test(arguments: [MissingEvidence.noBatch, .noLayoutChange, .unchangedHeight])
  func aHandoffWithoutEvidenceOfTheGrowthFails(missing: MissingEvidence) throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    let pinned = TestList.id(built.pinned)
    switch missing {
    case .noBatch: samples[built.index].batchApplied = false
    case .noLayoutChange: samples[built.index].heightChangeApplied = false
    case .unchangedHeight:
      let before = try #require(samples[built.index - 1].uniqueRow(pinned))
      let position = try #require(samples[built.index].rows.firstIndex { $0.rowID == pinned })
      let after = samples[built.index].rows[position]
      samples[built.index].rows[position] = RowObservation(
        rowID: pinned, minY: after.minY + after.height - before.height, height: before.height, order: after.order,
        visible: after.visible)
    }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.illegalRepick), "\(result.failures)")
  }

  /// The pinned row survives the batch: dropped from the batch's sample, where it still shows, the handoff has
  /// no evidence and is an illegal repick.
  @Test func anOutgoingRowMissingFromTheBatchSampleFails() throws {
    let drag = TestGesture(lift: false, heights: Array(repeating: 150, count: 80)).build()
    let built = try Self.phase(.drag, drag.frames, from: 12, reference: .topAnchor, gesture: drag.gesture)
    var samples = built.record.samples
    let pinned = TestList.id(built.pinned)
    let shown = try #require(samples[built.index].uniqueRow(pinned))
    #expect(TestList.viewport.isVisible(minY: shown.minY, height: shown.height))
    samples[built.index].rows.removeAll { $0.rowID == pinned }
    let result = TestList.evaluate(TestList.record(.drag, samples, gesture: drag.gesture))
    #expect(result.reasons.contains(.illegalRepick), "\(result.failures)")
    #expect(result.illegalHandoffs == [built.index])
  }

  /// The pinned row drawn 10 pt off where the batch left it, its gap to the kept row changed: the handoff
  /// fails on the outgoing row.
  @Test func anOutgoingRowOffItsPlaceFails() throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    let pinned = TestList.id(built.pinned)
    let position = try #require(samples[built.index].rows.firstIndex { $0.rowID == pinned })
    let row = samples[built.index].rows[position]
    samples[built.index].rows[position] = RowObservation(
      rowID: pinned, minY: row.minY - 10, height: row.height, order: row.order, visible: row.visible)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.batchHandoffs == [built.index])
    #expect(result.failures.contains { $0.anchor == "outgoing" && $0.reason == .deviationExceeded(points: 10) })
  }

  /// Rows between the two that the batch may have changed (here the kept row one store place farther from the
  /// pinned one) leave where the batch left the pinned row unprovable: inconclusive, never a pass.
  @Test func anOutgoingRowWithoutRigidRowsBetweenIsInconclusive() throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    let next = TestList.id(built.pinned + 1)
    samples[built.index].anchorOrders = samples[built.index].anchorOrders.map {
      $0.rowID == next ? RowOrder(rowID: next, order: built.pinned + 2) : $0
    }
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(!result.passed)
    #expect(result.inconclusive.contains { $0.anchor == "outgoing" && $0.reason == .mutationOverlaps(.handoff) })
  }

  /// A batch flag the report did not log (the key missing or null) reads as a batch for the late pan rule, but
  /// is no evidence that one was presented: the same handoff is an illegal repick.
  @Test(arguments: [false, true])
  func aHandoffAtAnUnloggedBatchFails(null: Bool) throws {
    let built = try Self.phase(.scriptedScroll, Self.scripted(), from: 20, reference: .topAnchor)
    var samples = built.record.samples
    samples[built.index] = try ProbeSample.unlogged(samples[built.index], null: null)
    #expect(samples[built.index].batchApplied)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, samples))
    #expect(result.reasons.contains(.illegalRepick), "\(result.failures)")
    #expect(result.batchHandoffs.isEmpty)
  }

  enum MissingEvidence: CaseIterable {
    case noBatch
    case noLayoutChange
    case unchangedHeight
  }

  /// A repick to the R6 anchor at a sample that presents no batch, with the pinned row tagged as changed from
  /// an earlier batch and drawn 10 pt off, is no handoff at a batch: the pinned row is still judged.
  @Test(arguments: [false, true])
  func anEarlyRepickOnAStaleTagFails(batchApplied: Bool) throws {
    let samples = TestList.samples(Self.scripted(), scroll: true)
    let batch = try #require(Self.batchSample(in: samples, from: 20))
    let pinned = TestList.id(batch.pinned)
    let next = TestList.id(batch.pinned + 1)
    var mutated = samples
    mutated[batch.index].changedRows = [pinned]
    mutated[batch.index].changedOrders = [batch.pinned]
    mutated[batch.index].heightChangeApplied = true
    mutated[batch.index].batchApplied = batchApplied
    for index in batch.index..<mutated.count {
      guard mutated[index].topAnchor?.rowID == pinned, let row = mutated[index].uniqueRow(next) else { break }
      mutated[index].topAnchor = AnchorObservation(rowID: next, minY: row.minY, height: row.height)
    }
    let position = try #require(mutated[batch.index].rows.firstIndex { $0.rowID == pinned })
    let row = mutated[batch.index].rows[position]
    mutated[batch.index].rows[position] = RowObservation(
      rowID: pinned, minY: row.minY + 10, height: row.height, order: row.order, visible: row.visible)
    let result = TestList.evaluate(TestList.record(.scriptedScroll, mutated))
    #expect(!result.passed)
    #expect(result.reasons.contains(.illegalRepick), "\(result.failures)")
  }
}
