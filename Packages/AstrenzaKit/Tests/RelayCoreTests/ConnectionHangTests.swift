import AstrenzaCore
import Testing

@testable import RelayCore

/// Attempts and sockets through which nothing comes, and nobody says so.
struct ConnectionHangTests {
  /// The path says something, or the app comes back before its sockets were closed.
  @Test(arguments: [ConnectionInput.pathUpdated, .networkPath(available: true), .foreground])
  func aSocketThatMayBeDeadHasTenSecondsForASignOfLife(news: ConnectionInput) {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    #expect(harness.send(news) == [.sendPing, .schedule(.signOfLife, at: harness.clock.now + .seconds(10))])
    #expect(harness.send(news).isEmpty, "one ping at a time")
    #expect(harness.send(.heard) == [.cancel(.signOfLife)], "anything is one")
    harness.send(news)
    harness.advance(by: .seconds(9))
    #expect(harness.machine.isOpen)
    let dead = harness.advance(by: .seconds(1))
    #expect(dead.contains(.close(code: 1000)) && dead.contains(.down))
    #expect(!harness.machine.isOpen)
  }

  /// A relay that sends anything is slow and not gone.
  @Test func anUnansweredQuestionAsksForASignOnlyWhenNothingCame() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    harness.advance(by: .seconds(20))
    let asked = harness.clock.now
    harness.advance(by: .seconds(5))
    harness.send(.heard)
    harness.advance(by: .seconds(7))
    #expect(harness.send(.unanswered(since: asked)).isEmpty)
    #expect(harness.send(.unanswered(since: harness.clock.now)).contains(.sendPing))
    #expect(harness.advance(by: .seconds(10)).contains(.close(code: 1000)))
  }

  @Test func anAttemptEndsAfterTenSecondsAndTheNextOnesLater() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    for limit: Int64 in [10, 20, 40, 60, 60] {
      #expect(harness.machine.phase == .connecting)
      #expect(!harness.advance(by: .milliseconds(limit * 1000 - 1)).contains(.close(code: 1000)), "\(limit)")
      let ended = harness.advance(by: .milliseconds(1))
      #expect(ended.contains(.close(code: 1000)) && ended.contains(.attemptFailed), "\(limit)")
      harness.advance(by: harness.reconnectDelay ?? .zero)
    }
    // One that opens starts over; one that fails in time is no slow one.
    harness.send(.opened)
    #expect(harness.clock.deadline(of: .attempt) == nil)
    harness.send(.closed(code: 1006))
    for _ in 0..<2 {
      harness.advance(by: harness.reconnectDelay ?? .zero)
      #expect(harness.clock.deadline(of: .attempt) == harness.clock.now + .seconds(10))
      harness.send(.closed(code: nil))
    }
  }

  @Test func aChangeOfPathStartsTheRunningAttemptAnew() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.advance(by: .seconds(6))
    let changed = harness.send(.networkPath(available: true))
    #expect(changed.filter { $0 == .close(code: 1000) || $0 == .open } == [.close(code: 1000), .open])
    #expect(harness.machine.failures == 0, "the relay did nothing wrong")
    harness.advance(by: .seconds(9))
    #expect(harness.machine.phase == .connecting, "the time runs anew too")
    // News without a change leaves it alone.
    #expect(harness.send(.pathUpdated).isEmpty)
  }
}
