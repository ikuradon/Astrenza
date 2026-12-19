import Foundation
import Testing

@testable import TimelineSpikeKit

/// Movements of the post being read that the chain fails wherever the rows around it hide them, on the recorded
/// flings of `FlingReleaseTests`: through a mutation window and its exit, through a batch while the finger holds the
/// list, with the whole list in the same frame, a row shown twice, and the release credit's timing. Also what passes:
/// a gap that changes by exactly the threshold.
struct FlingPostMovementTests {
  typealias Trace = FlingReleaseTests

  /// `record` with `sample` presenting a batch that tags `row` (a remeasure at an unchanged height): a mutation
  /// window over `sample` and the three after it.
  static func tagged(_ record: ProbePhaseRecord, at sample: Int, row: RowObservation) -> ProbePhaseRecord {
    Trace.edited(record) { samples in
      samples[sample].batchApplied = true
      samples[sample].changedRows = [row.rowID]
      samples[sample].changedOrders = [row.order ?? 0]
    }
  }

  /// The last row of `sample` in store order.
  static func lastRow(_ record: ProbePhaseRecord, at sample: Int) throws -> RowObservation {
    try #require(record.samples[sample].rows.max { ($0.order ?? 0) < ($1.order ?? 0) })
  }

  /// `record` with a second marker of `row` in `sample`: a copy at `minY`, visible or not.
  static func shownTwice(
    _ record: ProbePhaseRecord, at sample: Int, row: TimelineRowID, minY: Double, visible: Bool
  ) throws -> ProbePhaseRecord {
    let original = try #require(record.samples[sample].uniqueRow(row))
    return Trace.edited(record) { samples in
      samples[sample].rows.append(
        RowObservation(
          rowID: row, minY: minY, height: original.height, order: original.order, visible: visible))
    }
  }

  // MARK: - Mutation windows and batches

  /// A batch tags a row below the post in the deceleration, a window of four samples. The post moves 0.8 pt in the
  /// window's first sample and another 0.8 pt in the first sample after it: 1.6 pt off the trajectory of the last
  /// clean state there, while the rows around it, whose gaps start again after the window, show 0.8 pt only.
  @Test func aPostThatMovesThroughAWindowAndItsExitFails() throws {
    let record = try Trace.recorded()
    let window = 95
    let post = try #require(record.samples[window].topAnchor?.rowID)
    #expect(((window - 4)...(window + 5)).allSatisfy { record.samples[$0].topAnchor?.rowID == post })
    #expect(((window - 4)...(window + 8)).allSatisfy { !record.samples[$0].isTaggedChange })
    let batch = Self.tagged(record, at: window, row: try Self.lastRow(record, at: window))
    let still = Trace.evaluate(batch)
    #expect(still.verdict == .passed, "\(still.failures) \(still.inconclusive)")
    let moved = Trace.shifted(batch) { sample, row in
      guard row == post else { return 0 }
      return (sample >= window ? -0.8 : 0) + (sample >= window + 4 ? -0.8 : 0)
    }
    let result = Trace.evaluate(moved)
    #expect(result.verdict == .failed)
    #expect(result.failures.contains { $0.sampleIndex == window + 4 && $0.anchor == "top" }, "\(result.failures)")
    #expect(result.maxDeviation > 1.5)
  }

  /// While the finger holds the list, the post moves 2/3 pt in one sample and another 2/3 pt in the next, which
  /// presents a batch tagging the last row: the finger fails the post by 4/3 pt, whatever the rows show in the
  /// batch's window.
  @Test func aPostThatMovesThroughABatchUnderTheFingerFails() throws {
    let record = try Trace.recorded()
    let lift = try #require(record.liftIndex)
    let batch = 31
    #expect(batch < lift - 5 && record.samples[batch].touching)
    let post = try #require(record.samples[batch].topAnchor?.rowID)
    #expect(record.samples[batch - 1].topAnchor?.rowID == post)
    let tagged = Self.tagged(record, at: batch, row: try Self.lastRow(record, at: batch))
    let still = Trace.evaluate(tagged)
    #expect(still.verdict == .passed, "\(still.failures) \(still.inconclusive)")
    let moved = Trace.shifted(tagged) { sample, row in
      guard row == post else { return 0 }
      return (sample >= batch - 1 ? 2.0 / 3 : 0) + (sample >= batch ? 2.0 / 3 : 0)
    }
    let result = Trace.evaluate(moved)
    #expect(result.verdict == .failed)
    #expect(Trace.fails(result, at: batch, by: 4.0 / 3), "\(result.failures)")
  }

  // MARK: - One threshold for the post

  /// The whole list moves 0.9 pt in one frame and the post another 0.9 pt with it: each within the threshold
  /// against the other, 1.8 pt for the post. It fails, on a clean onset and in the onset span after a credited
  /// release.
  @Test func thePostAndTheListShareOneThreshold() throws {
    for (name, offset) in [(Trace.clean, 6), (Trace.release, 5)] {
      let record = try Trace.recorded(name)
      let lift = try #require(record.liftIndex)
      let start = lift + offset
      let post = try #require(record.samples[start].topAnchor?.rowID)
      let samples = record.samples
      #expect(samples[start].timestamp - samples[lift].timestamp <= FlingJudge.onsetSpan)
      let jump = Trace.shifted(record) { sample, row in
        guard sample >= start else { return 0 }
        return row == post ? 1.8 : 0.9
      }
      let result = Trace.evaluate(jump)
      #expect(result.verdict == .failed, "\(name)")
      #expect(result.failures.contains { $0.anchor == "top" }, "\(name): \(result.failures)")
      var withoutRows = DeviationEvaluator()
      withoutRows.judgesRowGaps = false
      #expect(Trace.evaluate(jump, evaluator: withoutRows).verdict == .failed, "\(name): on the chain alone")
    }
  }

  // MARK: - Rows shown twice

  /// One sample before a handoff the incoming post, on screen, jumps 4 pt and a second marker of it shows just below
  /// the screen; neither its step nor its gaps can be read there. Inconclusive, with the jump or without.
  @Test func aRowShownTwiceIsInconclusive() throws {
    let record = try Trace.recorded()
    let handoff = try Trace.firstHandoff(record)
    let before = handoff.index - 1
    #expect(record.samples[before].uniqueRow(handoff.incoming)?.visible == true)
    let below = record.viewport.maxY + 2
    for jump in [-4.0, 0] {
      let moved = Trace.shifted(record) { sample, row in sample == before && row == handoff.incoming ? jump : 0 }
      let twice = try Self.shownTwice(moved, at: before, row: handoff.incoming, minY: below, visible: false)
      let result = Trace.evaluate(twice)
      #expect(result.verdict == .inconclusive, "\(jump): \(result.failures) \(result.inconclusive)")
      #expect(result.inconclusiveReasons.contains(.rowObservedTwice))
    }
  }

  /// The post jumps 4 pt in one sample and a second marker shows it there too: the chain reads the post's anchor and
  /// fails, and the second marker adds that the sample is ambiguous. Never a pass.
  @Test func aPostShownTwiceThatJumpsFails() throws {
    let record = try Trace.recorded()
    let sample = 70
    let post = try #require(record.samples[sample].topAnchor?.rowID)
    let moved = Trace.shifted(record) { index, row in index == sample && row == post ? -4 : 0 }
    let copy = try #require(moved.samples[sample].uniqueRow(post))
    let twice = try Self.shownTwice(moved, at: sample, row: post, minY: copy.minY, visible: copy.visible)
    let result = Trace.evaluate(twice)
    #expect(result.verdict == .failed)
    #expect(result.failures.contains { $0.sampleIndex == sample }, "\(result.failures)")
    #expect(result.inconclusiveReasons.contains(.rowObservedTwice))
  }

  // MARK: - The threshold itself

  /// After the handoff the post moves 1/3 pt in one sample and 1 pt in all from the next: its gap to every row
  /// around it changes by exactly 1 pt, which passes; 4/3 pt fails. The same for the row after it, which only the
  /// gaps judge. The gaps measured are compared directly, so no rounding of their steps adds up past 1 pt.
  @Test func aGapThatChangesByExactlyTheThresholdPasses() throws {
    let record = try Trace.recorded(Trace.handoff)
    let handoff = try Trace.firstHandoff(record)
    let start = 55
    #expect(start > handoff.index + 4)
    let order = try #require(record.samples[start].order(of: handoff.incoming))
    let next = try #require(record.samples[start].rows.first { $0.order == order + 1 }?.rowID)
    for row in [handoff.incoming, next] {
      for (total, passes) in [(1.0, true), (4.0 / 3, false)] {
        let moved = Trace.shifted(record) { sample, id in
          guard id == row, sample >= start else { return 0 }
          return sample == start ? 1.0 / 3 : total
        }
        let result = Trace.evaluate(moved)
        let label = row == next ? "the next row" : "the post"
        if passes {
          #expect(result.verdict == .passed, "\(label): \(result.failures) \(result.inconclusive)")
        } else {
          #expect(result.verdict == .failed, "\(label)")
          #expect(
            result.failures.contains { $0.anchor == "rows" } && Trace.fails(result, at: start + 1, by: 4.0 / 3),
            "\(label): \(result.failures)")
        }
      }
    }
  }

  // MARK: - The release credit's bounds

  /// The credit's timing includes the interval into the origin: with the three samples before it 4, 8 and 12 ms
  /// earlier, that interval is 28.7 ms against 16.7 ms, the recorded release gets no credit, and its second step
  /// fails as without the credit.
  @Test func theCreditNeedsTheIntervalIntoTheOriginOnTime() throws {
    let record = try Trace.recorded()
    let origin = try #require(record.liftIndex)
    let early = Trace.edited(record) { samples in
      for (offset, milliseconds) in [(3, 4.0), (2, 8.0), (1, 12.0)] {
        samples[origin - offset].timestamp -= milliseconds / 1_000
      }
    }
    #expect(FlingOnset.isLate(samples: early.samples, into: origin))
    #expect(!FlingOnset.isLate(samples: record.samples, into: origin))
    let result = Trace.evaluate(early)
    #expect(result.verdict == .failed)
    #expect(Trace.fails(result, at: origin + 2, by: 1.203066297046007), "\(result.failures)")
  }

  /// The credit's bounds on the shortfalls themselves: they must agree within 1/3 pt, the least must be at least
  /// 0.5 pt (pixel rounding alone shows up to 0.2 pt), and at most what 3 ms cover at the fitted speed.
  @Test func theCreditIsBoundedOnEachSide() {
    let speed = 0.44
    #expect(FlingOnset.credit(shortfalls: [1.24, 1.14, 1.02], speed: speed) == 1.02)
    #expect(FlingOnset.credit(shortfalls: [0.2, 0.3, 0.25], speed: speed) == 0, "rounding alone")
    #expect(FlingOnset.credit(shortfalls: [0.49, 0.6, 0.7], speed: speed) == 0, "below the minimum")
    #expect(FlingOnset.credit(shortfalls: [0.5, 0.6, 0.7], speed: speed) == 0.5)
    #expect(FlingOnset.credit(shortfalls: [0.6, 1.0, 0.8], speed: speed) == 0, "steps that disagree")
    #expect(FlingOnset.credit(shortfalls: [1.33, 1.4, 1.5], speed: speed) == 0, "longer than 3 ms")
    #expect(FlingOnset.credit(shortfalls: [], speed: speed) == 0)
  }

  // MARK: - The row gaps only add failures

  /// On the recorded flings, as they are and with the post, every other row or the whole list moved around the
  /// onset, every sample the chain fails without the row gaps fails with them too, and nothing passes with them that
  /// fails without.
  @Test func theRowGapsOnlyAddFailures() throws {
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesRowGaps = false
    for name in [Trace.release, Trace.clean, Trace.handoff] {
      let record = try Trace.recorded(name)
      let lift = try #require(record.liftIndex)
      let post = try #require(record.samples[lift + 2].topAnchor?.rowID)
      var records = [record]
      for start in (lift - 1)...(lift + 6) {
        for points in [-1.5, -0.9, 0.9, 1.5] {
          records.append(Trace.shifted(record) { sample, row in sample >= start && row == post ? points : 0 })
          records.append(Trace.shifted(record) { sample, row in sample >= start && row != post ? points : 0 })
          records.append(Trace.shifted(record) { sample, _ in sample == start ? points : 0 })
        }
      }
      for mutated in records {
        let with = Trace.evaluate(mutated)
        let without = Trace.evaluate(mutated, evaluator: withoutRows)
        let failed = Set(with.failures.compactMap(\.sampleIndex))
        #expect(without.failures.compactMap(\.sampleIndex).allSatisfy(failed.contains), "\(name)")
        #expect(with.verdict != .passed || without.verdict == .passed, "\(name)")
      }
    }
  }
}
