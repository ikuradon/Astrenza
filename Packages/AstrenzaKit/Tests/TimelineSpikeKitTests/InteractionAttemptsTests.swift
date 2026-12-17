import Testing

@testable import TimelineSpikeKit

/// When a real drag or fling is tried again (`InteractionAttempts`): what the harnesses run and the strict checker
/// re-derives.
struct InteractionAttemptsTests {
  private let gap = InteractionAttempts.Outcome.inconclusive(touchGap: true, hitchWindowOnly: false)
  private let other = InteractionAttempts.Outcome.inconclusive(touchGap: false, hitchWindowOnly: false)
  private let hitch = InteractionAttempts.Outcome.inconclusive(touchGap: false, hitchWindowOnly: true)

  /// The attempts the rule makes when the attempts come out as `results`, in order: the prefix up to the first
  /// attempt after which it does not repeat.
  private func run(_ results: [InteractionAttempts.Outcome], hitchRetries: Int = 0) -> [InteractionAttempts.Outcome] {
    var made: [InteractionAttempts.Outcome] = []
    for result in results {
      made.append(result)
      if !InteractionAttempts.repeats(after: made, hitchRetries: hitchRetries) { break }
    }
    return made
  }

  @Test func touchGapAttemptsDoNotCount() {
    #expect(run([gap, gap, gap, .passed]) == [gap, gap, gap, .passed], "passes on attempt four")
    #expect(run([gap, other, gap, other, gap, .passed]) == [gap, other, gap, other, gap, .passed], "six in all")
  }

  @Test func sixAttemptsInAll() {
    #expect(run(Array(repeating: gap, count: 7) + [.passed]) == Array(repeating: gap, count: 6), "inconclusive")
    #expect(!InteractionAttempts.repeats(after: Array(repeating: gap, count: 6)))
    #expect(InteractionAttempts.repeats(after: Array(repeating: gap, count: 5)))
  }

  @Test func threeAttemptsThatCount() {
    #expect(run([other, other, other, .passed]) == [other, other, other], "stops at three")
    #expect(run([other, gap, other, other, .passed]) == [other, gap, other, other], "a touch gap among them")
  }

  @Test func aFailureOrAPassIsFinal() {
    #expect(run([.failed, .passed]) == [.failed])
    #expect(run([gap, .failed, .passed]) == [gap, .failed])
    #expect(run([.passed, .passed]) == [.passed])
    #expect(!InteractionAttempts.repeats(after: []))
  }

  /// Hitch retries are as before when no attempt has a touch gap: an attempt inconclusive only for a hitch or stall
  /// window gets up to N more attempts that count, within six in all.
  @Test func hitchRetriesAsBefore() {
    #expect(run([other, other, hitch, hitch, .passed], hitchRetries: 1) == [other, other, hitch, hitch])
    #expect(run([other, other, hitch, hitch, .passed], hitchRetries: 2) == [other, other, hitch, hitch, .passed])
    #expect(run([other, other, other, hitch, .passed], hitchRetries: 3) == [other, other, other])
    #expect(run(Array(repeating: hitch, count: 7), hitchRetries: 9) == Array(repeating: hitch, count: 6))
  }
}
