import Foundation
import Testing

@testable import TimelineSpikeKit

/// At a handoff on time the chain measures the step on the post it hands over; the incoming post, the one the user
/// reads from then on, is judged too, where its own step puts it against the chain's reference
/// (`DeviationEvaluator.incomingSteps`), on the recorded flings of `FlingReleaseTests`.
struct FlingIncomingStepTests {
  typealias Trace = FlingReleaseTests

  /// From the first handoff after the lift on, every row moves `list` points and the incoming post as much again.
  static func handover(_ record: ProbePhaseRecord, list: Double) throws -> ProbePhaseRecord {
    let handoff = try Trace.firstHandoff(record)
    return Trace.shifted(record) { sample, row in
      guard sample >= handoff.index else { return 0 }
      return row == handoff.incoming ? 2 * list : list
    }
  }

  /// The incoming post moves 2/3 or 0.9 pt against the rows at the handoff while the whole list moves as much with
  /// it: each within the threshold against the other, so neither the chain (measured on the post handed over) nor
  /// the row gaps see more, while the post being read moved twice that in one frame. It fails on the incoming post:
  /// after the recorded release (seed 15, its credit given), and in the onset span at the second deceleration step
  /// (seed 10), with and without the release's shape there. Without the check every one passes.
  @Test func anIncomingPostThatMovesWithAndAgainstTheListFails() throws {
    var unchecked = DeviationEvaluator()
    unchecked.judgesIncomingSteps = false
    for (name, release) in [(Trace.release, 0.0), (Trace.handoff, 0.0), (Trace.handoff, 1.0)] {
      let recorded = try Trace.recorded(name)
      let lift = try #require(recorded.liftIndex)
      let handoff = try Trace.firstHandoff(recorded)
      let record = Trace.shifted(recorded) { sample, _ in sample > lift ? release : 0 }
      for list in [2.0 / 3, 0.9] {
        let moved = try Self.handover(record, list: list)
        let result = Trace.evaluate(moved)
        #expect(result.verdict == .failed, "\(name) \(release) \(list)")
        if release == 0 {
          #expect(
            result.failures.contains { $0.anchor == "incoming" && $0.sampleIndex == handoff.index },
            "\(name) \(list): \(result.failures)")
          let without = Trace.evaluate(moved, evaluator: unchecked)
          #expect(without.verdict == .passed, "\(name) \(list): \(without.failures) \(without.inconclusive)")
        }
      }
    }
  }

  /// A plain handover, the incoming post moving with the list, passes: as recorded, and after a release's shape.
  @Test func aPlainHandoverPasses() throws {
    let handoff = try Trace.recorded(Trace.handoff)
    let lift = try #require(handoff.liftIndex)
    let records = [
      try Trace.recorded(Trace.release), handoff, Trace.shifted(handoff) { sample, _ in sample > lift ? 1 : 0 },
    ]
    for record in records {
      let result = Trace.evaluate(record)
      #expect(result.verdict == .passed, "\(result.failures) \(result.inconclusive)")
      #expect(!result.failures.contains { $0.anchor == "incoming" })
    }
  }

  /// The check only adds failures: on the two recorded flings with a handoff after the lift, and shifts of the incoming post, of the rows and of the
  /// whole list around the first handoff, every sample failed without it fails with it, and nothing passes with it
  /// that fails without.
  @Test func theIncomingStepOnlyAddsFailures() throws {
    var unchecked = DeviationEvaluator()
    unchecked.judgesIncomingSteps = false
    for name in [Trace.release, Trace.handoff] {
      let record = try Trace.recorded(name)
      let lift = try #require(record.liftIndex)
      let handoff = try Trace.firstHandoff(record)
      for start in (handoff.index - 1)...(handoff.index + 1) {
        for points in [-1.5, -0.9, 0.9, 1.5] {
          let mutations = [
            Trace.shifted(record) { sample, row in sample >= start && row == handoff.incoming ? points : 0 },
            Trace.shifted(record) { sample, row in sample >= start && row != handoff.incoming ? points : 0 },
            Trace.shifted(record) { sample, _ in sample == start || sample == lift + 1 ? points : 0 },
          ]
          for mutated in mutations {
            let with = Trace.evaluate(mutated)
            let without = Trace.evaluate(mutated, evaluator: unchecked)
            let failed = Set(with.failures.compactMap(\.sampleIndex))
            #expect(without.failures.compactMap(\.sampleIndex).allSatisfy(failed.contains), "\(name)")
            #expect(with.verdict != .passed || without.verdict == .passed, "\(name)")
          }
        }
      }
    }
  }
}
