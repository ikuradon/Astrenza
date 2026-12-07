import Testing

@testable import AstrenzaCore

struct TimeTests {
  @Test func instantArithmetic() {
    let start = Instant.seconds(10)
    #expect(start + .seconds(5) == Instant(milliseconds: 15_000))
    #expect(start - .milliseconds(1) == Instant(milliseconds: 9999))
    #expect(Instant.seconds(12) - start == .seconds(2))
    #expect(Interval.minutes(2) == .seconds(120))
    #expect(Interval.hours(1) == .minutes(60))
    #expect(Interval.seconds(3) * 4 == .seconds(12))
  }

  @Test func timersFireInDeadlineThenScheduleOrder() {
    var clock = ManualClock<String>()
    clock.schedule("late", at: .seconds(5))
    clock.schedule("b", at: .seconds(2))
    clock.schedule("a", at: .seconds(2))
    clock.schedule("first", at: .seconds(1))
    #expect(clock.nextDeadline == .seconds(1))
    #expect(clock.advance(to: .seconds(2)) == ["first", "b", "a"])
    #expect(clock.now == .seconds(2))
    #expect(clock.pendingKeys == ["late"])
  }

  @Test func reschedulingMovesATimerAndCancelRemovesIt() {
    var clock = ManualClock<String>(now: .seconds(1))
    clock.schedule("x", at: .seconds(3))
    clock.schedule("y", at: .seconds(4))
    clock.schedule("x", at: .seconds(10))
    clock.cancel("y")
    #expect(clock.advance(by: .seconds(5)).isEmpty)
    #expect(clock.now == .seconds(6))
    #expect(clock.deadline(of: "x") == .seconds(10))
    #expect(clock.popNext(notAfter: .seconds(100)) == "x")
    #expect(clock.now == .seconds(10))
    #expect(clock.nextDeadline == nil)
  }

  @Test func overdueTimersNeverMoveTheClockBack() {
    var clock = ManualClock<Int>(now: .seconds(10))
    clock.schedule(1, at: .seconds(3))
    #expect(clock.advance(to: .seconds(10)) == [1])
    #expect(clock.now == .seconds(10))
  }

  @Test func seededRandomIsReproducibleAndInRange() {
    var first = SeededRandom(seed: 7)
    var second = SeededRandom(seed: 7)
    let values = (0..<100).map { _ in first.int64(in: -5...5) }
    #expect(values == (0..<100).map { _ in second.int64(in: -5...5) })
    #expect(values.allSatisfy { (-5...5).contains($0) })
    #expect(Set(values).count == 11)
    let fork = first.fork(1)
    #expect(fork != first.fork(2))
    #expect(first == second)
  }
}
