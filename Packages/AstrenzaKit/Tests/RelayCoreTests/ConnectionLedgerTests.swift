import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

private let relay = RelayURL("wss://relay-a.example")

/// How often the app may connect to a relay, whoever asks (decision 0002, "Connecting anew has a floor").
struct ConnectionLedgerTests {
  /// The ledger with one relay in it.
  private final class Book {
    var ledger = ConnectionLedger()

    func begin(rule: ConnectionLedger.Rule = .held, now: Instant) -> ConnectionHold? {
      ledger.begin(relay, rule: rule, now: now)
    }

    func ended(reached: Bool, now: Instant) { ledger.ended(relay, reached: reached, now: now) }
    func pass(now: Instant) -> Bool { ledger.pass(relay, now: now) }
    func refused(_ retryAfter: Interval? = nil, now: Instant) -> Interval {
      ledger.refused(relay, retryAfter: retryAfter, now: now)
    }

    /// Attempts made one after the other until one is held back: how many went, and until when none does.
    func connect(now: Instant, reached: Bool = true) -> (went: Int, hold: ConnectionHold?) {
      for count in 0..<100 {
        if let hold = begin(now: now) { return (count, hold) }
        ended(reached: reached, now: now)
      }
      return (100, nil)
    }
  }

  @Test func fiveAreSavedUpAndOneMoreComesEachMinute() {
    let book = Book()
    let start = Instant.seconds(1000)
    let first = book.connect(now: start)
    #expect(first.went == 5)
    #expect(first.hold == ConnectionHold(until: start + .minutes(1), reason: .floor))
    #expect(book.connect(now: start + .seconds(59)).went == 0)
    #expect(book.connect(now: start + .minutes(1)).went == 1)
    #expect(book.connect(now: start + .minutes(3)).went == 2)
    #expect(book.connect(now: start + .hours(9)).went == 5, "no more than five are saved up")
    let other = book.ledger.begin(RelayURL("wss://relay-b.example"), now: start + .hours(9))
    #expect(other == nil, "each relay has its own")
  }

  @Test func attemptsThatReachedNobodyAreFree() {
    let book = Book()
    #expect(book.connect(now: .zero, reached: false).went == 100)
    #expect(book.connect(now: .zero).went == 5)
  }

  /// Six accounts that start together: whether the first five reach the relay is not known yet.
  @Test func attemptsThatRunCountUntilTheyAreOver() {
    let book = Book()
    let begun = (0..<6).map { _ in book.begin(now: .zero) }
    #expect(begun == [nil, nil, nil, nil, nil, ConnectionHold(until: .zero + .minutes(1), reason: .floor)])
    book.ended(reached: false, now: .zero)
    #expect(book.begin(now: .zero) == nil)
  }

  @Test func aPullPassesOnceAMinute() {
    let book = Book()
    _ = book.connect(now: .zero)
    #expect(book.pass(now: .zero))
    #expect(!book.pass(now: .seconds(59)))
    let (went, hold) = book.connect(now: .seconds(10))
    #expect(went == 1)
    #expect(hold == ConnectionHold(until: .seconds(70), reason: .floor), "the wait after it is no longer than a minute")
  }

  /// A signature, a payment or a message somebody waits for.
  @Test func whatSomebodyWaitsForIsCountedAndNeverHeldBack() {
    let book = Book()
    _ = book.refused(now: .zero)
    for _ in 0..<20 {
      #expect(book.begin(rule: .counted, now: .minutes(1)) == nil)
      book.ended(reached: true, now: .minutes(1))
    }
    #expect(book.connect(now: .minutes(1)).went == 0)
  }

  // MARK: - Relays that want fewer connections

  @Test func aRefusalWaitsTwiceAsLongEachTimeUntilAConnectionProvedHealthy() {
    let book = Book()
    var now = Instant.zero
    var waits: [Int64] = []
    for _ in 0..<7 {
      let wait = book.refused(now: now)
      waits.append(wait.milliseconds / 1000)
      let until = now + wait
      let hold = book.begin(now: until - .milliseconds(1))
      #expect(hold == ConnectionHold(until: until, reason: .refused))
      #expect(!book.pass(now: now), "a pull does not skip it")
      now = until
    }
    #expect(waits == [30, 60, 120, 240, 480, 900, 900])
    book.ledger.provedHealthy(relay)
    #expect(book.refused(now: now) == .seconds(30))
  }

  @Test(arguments: [("5", 5), ("31536000", 900), ("999999999999999999999999", 900), ("soon", 30), ("-5", 30)])
  func aRelaySaysHowLongWithinBounds(said: String, waits: Int64) {
    let book = Book()
    let retryAfter = ConnectionEnd.retryAfter(said, unixTime: 1_700_000_000)
    #expect(book.refused(retryAfter, now: .zero) == .seconds(waits))
  }

  /// "At once" again and again is what got the device refused.
  @Test func aRelayThatSaysAtOnceIsNotTakenAtItsWordForLong() {
    let book = Book()
    let waits = (0..<4).map { book.refused(.zero, now: .hours($0)).milliseconds }
    #expect(waits == [1000, 2000, 4000, 8000])
  }

  /// 1_700_000_000 is Tue, 14 Nov 2023 22:13:20 GMT.
  @Test(arguments: [
    ("Tue, 14 Nov 2023 22:15:20 GMT", Interval.seconds(120)), ("Tue, 14 Nov 2023 22:00:00 GMT", .zero),
    (" 7 ", .seconds(7)), ("Fri, 31 Dec 9999 23:59:59 GMT", .hours(24)), ("", nil), ("in a while", nil), ("٣", nil),
  ])
  func theHeaderIsSecondsOrADate(text: String, wait: Interval?) {
    #expect(ConnectionEnd.retryAfter(text, unixTime: 1_700_000_000) == wait)
  }

  /// Two accounts are turned away in the same moment.
  @Test func accountsTurnedAwayTogetherWereTurnedAwayOnce() {
    let book = Book()
    #expect(book.refused(now: .zero) == .seconds(30))
    #expect(book.refused(now: .seconds(1)) == .seconds(29))
    #expect(book.refused(now: .seconds(40)) == .seconds(60))
  }
}

extension Instant {
  fileprivate static func minutes(_ value: Int64) -> Instant { .zero + .minutes(value) }
  fileprivate static func hours(_ value: Int64) -> Instant { .zero + .hours(value) }
}
