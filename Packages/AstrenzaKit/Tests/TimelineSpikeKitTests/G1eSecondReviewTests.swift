import Foundation
import Testing

@testable import TimelineSpikeKit

/// Replays of the second G1e review (B1): a late third sample after a change no longer closes the
/// post-change window, a stall four samples after it is never excused, and every failure of the earlier
/// rule is kept.
extension G1eReplayTests {
  /// The second review's replay: growth tagged on 40 presents a compensated +2 pt on 43; 44 and 45 are
  /// clean; 46 onward is a skipped frame late (+17 ms, back on the deceleration at the new timestamps); 47
  /// holds at 46's position, `extraMs` later still (with 17 ms also on every later sample), and 48 resumes
  /// the deceleration. The late third sample used to close the window, so the stall on 47 opened an
  /// ordinary hitch window and passed (0.546, 0.546 and 0.524 pt, 5.3 to 10.3 pt behind the clean trace).
  func lateThirdTrace(extraMs: Double) -> Trace {
    var built = TestGesture().build()
    let clean = TestList.samples(built.frames, scroll: true)
    let grown = (clean[43].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    built.frames[40].changed = [grown]
    for index in 43..<built.frames.count {
      built.frames[index].heights[grown] += 2
      built.frames[index].shift -= 2
    }
    for index in 46..<built.frames.count {
      built.frames[index].time += 0.017
      if index == 47 || (extraMs >= 17 && index > 47) { built.frames[index].time += extraMs / 1_000 }
      built.frames[index].top = TestList.aligned(built.decelerationTop(at: built.frames[index].time))
    }
    built.frames[47].top = built.frames[46].top
    let samples = TestList.samples(built.frames, scroll: true)
    let record = TestList.record(.fling, samples, gesture: built.gesture, liftIndex: built.liftIndex, decay: 0.998)
    let offTrace = built.frames.indices.map { index -> Double in
      guard index >= built.lift else { return 0 }
      let frame = built.frames[index]
      return abs(frame.top - TestList.aligned(built.decelerationTop(at: frame.time)))
    }
    return Trace(result: TestList.evaluate(record), offTrace: offTrace)
  }

  /// The window runs on through the late third sample to the first clean on-time sample after it (48),
  /// and the stall on 47 is judged on the trajectory of the last clean sample (45): it fails at every delay.
  @Test(arguments: [0.0, 9, 17])
  func reviewReplayStallAfterALateThirdSampleFails(extraMs: Double) {
    let replay = lateThirdTrace(extraMs: extraMs)
    let label = "+\(Int(extraMs)) ms"
    #expect(replay.offTrace[47] > 5, "\(label): \(replay.offTrace[47])")
    #expect(replay.result.postChangeSamples == [44, 45, 46, 47, 48], "\(label): \(replay.result.postChangeSamples)")
    #expect(replay.result.excusedSamples.isEmpty, "\(label): \(replay.result.excusedSamples)")
    #expect(replay.result.verdict == .failed, "\(label): max \(replay.result.maxDeviation)")
    let failure = replay.result.failures.first { $0.sampleIndex == 47 }
    if case .deviationExceeded(let points) = failure?.reason {
      #expect(points > 5, "\(label): deviation \(points)")
    } else {
      Issue.record("\(label): sample 47 must fail on its deviation: \(replay.result.failures)")
    }
  }

  /// The second review's isolated stall four samples after the change, behind three clean samples: the
  /// window covers the fourth sample, so the stall is never excused, at every delay (11 pt behind the
  /// clean trace at +17 ms, where it passed before).
  @Test(arguments: [0.0, 4, 9, 11, 17])
  func reviewReplayIsolatedStallFourSamplesAfterChangeFails(delayMs: Double) {
    let replay = trace(after: 4, motion: .stall, delayMs: delayMs)
    let label = "+\(Int(delayMs)) ms"
    if delayMs == 17 { #expect(abs(replay.offTrace[47] - 11) < 1e-6, "\(replay.offTrace[47])") }
    #expect(replay.result.postChangeSamples.contains(47), "\(label): \(replay.result.postChangeSamples)")
    #expect(!replay.result.excusedSamples.contains(47), "\(label): \(replay.result.excusedSamples)")
    #expect(replay.result.verdict == .failed, "\(label): max \(replay.result.maxDeviation)")
    #expect(replay.result.failures.contains { $0.sampleIndex == 47 }, "\(label): \(replay.result.failures)")
    let earlier = trace(after: 4, motion: .stall, delayMs: delayMs, rule: false).result
    #expect(earlier.passed, "\(label): \(earlier.failures)")
  }

  /// The second review's low-speed case: a skipped-frame stall right after a change late in the
  /// deceleration. The earlier rule re-seeds at the stall and fails the catch-up three samples later
  /// (1.251 pt against the stall's trajectory); the post-change rule judges the window against the last
  /// clean trajectory (0.895 pt; the trace is at most 1 pt from the clean one). Every failure of the earlier
  /// rule is kept, so the phase still fails on that sample.
  @Test func earlierRuleFailuresAreKept() {
    let earlier = trace(change: 118, after: 1, motion: .stall, delayMs: 17, rule: false)
    #expect(earlier.result.verdict == .failed)
    #expect(earlier.result.failures.map(\.sampleIndex) == [122], "\(earlier.result.failures)")
    let replay = trace(change: 118, after: 1, motion: .stall, delayMs: 17)
    #expect(replay.result.postChangeSamples == [119, 120, 121, 122], "\(replay.result.postChangeSamples)")
    #expect(replay.result.verdict == .failed, "max \(replay.result.maxDeviation)")
    #expect(replay.result.failures.map(\.description) == earlier.result.failures.map(\.description))
    #expect(abs(replay.result.maxDeviation - earlier.result.maxDeviation) < 1e-12)
  }
}
