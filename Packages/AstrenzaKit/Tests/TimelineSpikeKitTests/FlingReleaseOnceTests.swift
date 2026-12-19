import Foundation
import Testing

@testable import TimelineSpikeKit

/// The release credit belongs to the step after the origin and is used once (`FlingWalker.release`): after a broken
/// chain the walker re-bases the model, and the first step after it is judged like an onset, never with the credit.
struct FlingReleaseOnceTests {
  typealias Trace = FlingReleaseTests

  /// The recorded release with the post handed over at its later handoff missing from the handoff's sample (from its
  /// rows and its store orders): the handoff cannot be measured, the chain breaks there, and `points` move every row
  /// in the sample after it.
  static func broken(by points: Double) throws -> (record: ProbePhaseRecord, handoff: Int) {
    let record = try Trace.recorded()
    let handoff = try Trace.firstHandoff(record)
    let outgoing = try #require(record.samples[handoff.index - 1].topAnchor?.rowID)
    let edited = Trace.edited(record) { samples in
      samples[handoff.index].rows.removeAll { $0.rowID == outgoing }
      samples[handoff.index].anchorOrders.removeAll { $0.rowID == outgoing }
    }
    return (Trace.shifted(edited) { sample, _ in sample == handoff.index + 1 ? points : 0 }, handoff.index)
  }

  /// 0.9 pt for one sample right after the break: the step after it fails frame to frame, as without the credit.
  @Test func aJumpAfterABrokenChainFails() throws {
    let (record, handoff) = try Self.broken(by: 0.9)
    let result = Trace.evaluate(record)
    #expect(result.inconclusiveReasons.contains(.handoffWithoutBridge))
    #expect(result.verdict == .failed)
    #expect(Trace.fails(result, at: handoff + 2, by: 1.5445717740536477), "\(result.failures)")
  }

  /// Without the jump, the steps after the break get no credit added and nothing fails there.
  @Test func aBrokenChainGetsNoSecondCredit() throws {
    let (record, handoff) = try Self.broken(by: 0)
    let result = Trace.evaluate(record)
    #expect(result.verdict == .inconclusive, "\(result.failures)")
    #expect(!result.failures.contains { $0.sampleIndex == handoff + 2 })
  }
}
