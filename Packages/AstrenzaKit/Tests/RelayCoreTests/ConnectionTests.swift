import AstrenzaCore
import Testing

@testable import RelayCore

/// Drives one connection machine with a manual clock: timers the machine asks for fire when the test advances time.
struct ConnectionHarness {
  var machine: ConnectionMachine
  var clock = ManualClock<ConnectionTimer>()
  var log: [(Instant, ConnectionCommand)] = []

  init(policy: ConnectionPolicy, seed: UInt64 = 1, config: ConnectionConfig = ConnectionConfig()) {
    machine = ConnectionMachine(policy: policy, config: config, random: SeededRandom(seed: seed))
  }

  @discardableResult
  mutating func send(_ input: ConnectionInput) -> [ConnectionCommand] {
    let commands = machine.handle(input, now: clock.now)
    for command in commands {
      log.append((clock.now, command))
      switch command {
      case .schedule(let timer, let deadline): clock.schedule(timer, at: deadline)
      case .cancel(let timer): clock.cancel(timer)
      default: break
      }
    }
    return commands
  }

  /// Advances to `instant`, firing due timers in order; returns the commands they produced.
  @discardableResult
  mutating func advance(to instant: Instant) -> [ConnectionCommand] {
    var commands: [ConnectionCommand] = []
    while let timer = clock.popNext(notAfter: instant) { commands += send(.timer(timer)) }
    _ = clock.advance(to: instant)
    return commands
  }

  @discardableResult
  mutating func advance(by interval: Interval) -> [ConnectionCommand] {
    advance(to: clock.now + interval)
  }

  /// Runs to the next `.open`, failing the attempt immediately; returns the delay waited.
  mutating func failNextAttempt() -> Interval {
    guard case .waiting(let until) = machine.phase else { return .zero }
    let start = clock.now
    advance(to: until)
    send(.closed(code: nil))
    return until - start
  }

  var reconnectDelay: Interval? {
    guard case .waiting(let until) = machine.phase else { return nil }
    return until - clock.now
  }
}

struct ConnectionTests {
  static func within(_ delay: Interval?, _ base: Int64) -> Bool {
    guard let delay else { return false }
    return (base * 800...base * 1200).contains(delay.milliseconds)
  }

  @Test func keepConnectsOnForegroundAndBacksOffExponentiallyUpToTheCap() {
    var harness = ConnectionHarness(policy: .keep)
    #expect(harness.send(.foreground).contains(.open))
    harness.send(.closed(code: nil))
    var delays: [Interval] = []
    if let first = harness.reconnectDelay { delays.append(first) }
    for _ in 0..<7 {
      _ = harness.failNextAttempt()
      if let delay = harness.reconnectDelay { delays.append(delay) }
    }
    let bases: [Int64] = [1, 2, 4, 8, 16, 30, 30, 30]
    #expect(delays.count == bases.count)
    for (delay, base) in zip(delays, bases) {
      #expect(Self.within(delay, base), "delay \(delay) for base \(base) s")
    }
  }

  @Test func aFailedAttemptIsReportedApartFromADrop() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    let failed = harness.send(.closed(code: nil))
    #expect(failed.contains(.attemptFailed))
    #expect(!failed.contains(.down))
    harness.advance(by: .seconds(2))
    harness.send(.opened)
    let dropped = harness.send(.closed(code: 1006))
    #expect(dropped.contains(.down))
    #expect(!dropped.contains(.attemptFailed))
  }

  @Test func jitterComesFromTheSeed() {
    func delays(seed: UInt64) -> [Interval] {
      var harness = ConnectionHarness(policy: .keep, seed: seed)
      harness.send(.foreground)
      harness.send(.closed(code: nil))
      var result: [Interval] = []
      for _ in 0..<5 {
        if let delay = harness.reconnectDelay { result.append(delay) }
        _ = harness.failNextAttempt()
      }
      return result
    }
    #expect(delays(seed: 3) == delays(seed: 3))
    #expect(delays(seed: 3) != delays(seed: 4))
  }

  @Test func backoffDoesNotResetOnOpen() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    for _ in 0..<3 { _ = harness.failNextAttempt() }
    #expect(harness.machine.failures == 4)
    // Opens, answers, but drops after 5 s: not healthy.
    harness.advance(by: harness.reconnectDelay ?? .zero)
    harness.send(.opened)
    harness.send(.answered)
    harness.advance(by: .seconds(5))
    harness.send(.closed(code: 1006))
    #expect(harness.machine.failures == 5)
    #expect(Self.within(harness.reconnectDelay, 16))
    #expect(!harness.log.contains { $0.1 == .healthy })
  }

  @Test func backoffResetsAfterThirtySecondsOpenAndAnAnswer() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    for _ in 0..<3 { _ = harness.failNextAttempt() }
    harness.advance(by: harness.reconnectDelay ?? .zero)
    harness.send(.opened)
    harness.advance(by: .seconds(10))
    harness.send(.answered)
    #expect(harness.advance(by: .seconds(19)).isEmpty)
    #expect(harness.machine.failures == 4)
    let atThirty = harness.advance(by: .seconds(1))
    #expect(atThirty.contains(.healthy))
    #expect(atThirty.contains(.failing(false)))
    #expect(harness.machine.failures == 0)
    harness.send(.closed(code: 1006))
    #expect(Self.within(harness.reconnectDelay, 1))
  }

  @Test func openWithoutAnswerIsNotHealthyUntilTheRelayAnswers() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    _ = harness.failNextAttempt()
    harness.advance(by: harness.reconnectDelay ?? .zero)
    harness.send(.opened)
    harness.advance(by: .seconds(45))
    #expect(harness.machine.failures == 2)
    #expect(harness.send(.answered).contains(.healthy))
    #expect(harness.machine.failures == 0)
  }

  @Test func closeCode4000NeverReconnects() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    let commands = harness.send(.closed(code: 4000))
    #expect(commands.contains(.down))
    #expect(commands.contains(.closedForGood))
    #expect(harness.machine.phase == .closedForGood)
    harness.send(.background)
    #expect(harness.send(.foreground).isEmpty)
    #expect(harness.send(.networkPath(available: true)).isEmpty)
    #expect(harness.advance(by: .hours(2)).isEmpty)
  }

  @Test func suppressionStartsAfterSustainedFailureGrowsAndReconnectsContinue() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    for _ in 0..<3 { _ = harness.failNextAttempt() }
    #expect(harness.machine.suppressedUntil == nil)
    _ = harness.failNextAttempt()  // Fifth failure.
    let first = harness.machine.suppressedUntil
    #expect(first == harness.clock.now + .minutes(5))
    #expect(harness.reconnectDelay != nil, "reconnects go on under suppression")
    // Keep failing until the suppression expires, then once more: the next level is 10 minutes.
    while harness.clock.now < first ?? .zero { _ = harness.failNextAttempt() }
    #expect(harness.machine.suppressedUntil == harness.clock.now + .minutes(10))
    for _ in 0..<200 { _ = harness.failNextAttempt() }
    let suppressions = harness.log.compactMap { entry -> Interval? in
      if case .suppressed(let until) = entry.1 { return until - entry.0 }
      return nil
    }
    #expect(suppressions.prefix(5) == [.minutes(5), .minutes(10), .minutes(20), .minutes(40), .hours(1)])
    #expect(suppressions.allSatisfy { $0 <= .hours(1) })
    // A healthy connection lifts it.
    harness.advance(by: harness.reconnectDelay ?? .zero)
    harness.send(.opened)
    harness.send(.answered)
    let healthy = harness.advance(by: .seconds(30))
    #expect(healthy.contains(.unsuppressed))
    #expect(harness.machine.suppressedUntil == nil)
  }

  @Test func lazyConnectsOnDemandAndClosesAfterTheIdleGrace() {
    var harness = ConnectionHarness(policy: .lazy)
    #expect(harness.send(.foreground).isEmpty)
    #expect(harness.send(.demand(true)).contains(.open))
    harness.send(.opened)
    harness.send(.demand(false))
    harness.advance(by: .seconds(20))
    harness.send(.demand(true))
    #expect(harness.advance(by: .seconds(60)).contains(.close(code: 1000)) == false)
    harness.send(.demand(false))
    let closing = harness.advance(by: .seconds(30))
    #expect(closing.contains(.close(code: 1000)))
    #expect(closing.contains(.down))
    #expect(harness.machine.phase == .idle)
    // A lazy relay without demand does not reconnect after a failure: it waits out the backoff and stays idle.
    harness.send(.demand(true))
    harness.send(.demand(false))
    harness.send(.closed(code: nil))
    #expect(harness.reconnectDelay != nil)
    #expect(harness.advance(by: .seconds(60)).contains(.open) == false)
    #expect(harness.machine.phase == .idle)
  }

  /// L7: requests cancelled while the lazy relay connects leave it without demand; the failed attempt still backs off,
  /// so a submit-cancel cycle cannot open the relay again at once.
  @Test func aLazyAttemptThatFailsAfterItsDemandWentAwayStillBacksOff() {
    var harness = ConnectionHarness(policy: .lazy)
    #expect(harness.send(.demand(true)).contains(.open))
    for round in 1...4 {
      // The requests are cancelled while connecting, then the attempt fails.
      harness.send(.demand(false))
      harness.send(.closed(code: nil))
      #expect(harness.reconnectDelay != nil, "round \(round): the failed attempt backs off")
      // New demand waits for the backoff instead of opening at once.
      #expect(harness.send(.demand(true)).contains(.open) == false, "round \(round): opened at once")
      #expect(
        harness.advance(by: harness.reconnectDelay ?? .zero).contains(.open), "round \(round): never reopened")
    }
    #expect(harness.machine.failures == 4)
  }

  @Test func backgroundClosesAndForegroundReconnects() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    let closing = harness.send(.background)
    #expect(closing.contains(.close(code: 1000)))
    #expect(closing.contains(.down))
    #expect(harness.send(.closed(code: 1000)).isEmpty, "our own close is not a failure")
    #expect(harness.machine.failures == 0)
    #expect(harness.send(.foreground).contains(.open))
  }

  @Test func networkPathLossClosesAndItsReturnRetriesAtOnce() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    _ = harness.failNextAttempt()
    #expect(harness.reconnectDelay != nil)
    harness.send(.networkPath(available: false))
    #expect(harness.machine.phase == .offline)
    #expect(harness.send(.networkPath(available: true)).contains(.open))
    // A path change while waiting also retries at once.
    harness.send(.closed(code: nil))
    let retry = harness.send(.networkPath(available: true))
    #expect(retry.contains(.cancel(.reconnect)))
    #expect(retry.contains(.open))
  }

  /// Connections that opened at different times ping at the same moments, at most two minutes after they opened or the
  /// relay answered the last one.
  @Test(arguments: [(0, 120), (7, 120), (119, 120), (120, 240), (200, 240)])
  func allConnectionsPingAtTheSameMoments(opened: Int64, first: Int64) {
    var harness = ConnectionHarness(policy: .keep)
    _ = harness.advance(to: .seconds(opened))
    harness.send(.foreground)
    harness.send(.opened)
    #expect(harness.clock.deadline(of: .ping) == .seconds(first))
    #expect(harness.advance(to: .seconds(first)).contains(.sendPing))
    _ = harness.advance(to: .seconds(first + 3))
    harness.send(.pong)
    #expect(harness.clock.deadline(of: .ping) == .seconds(first + 120))
  }

  @Test func pingTimeoutDropsTheConnection() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    #expect(harness.advance(by: .seconds(120)).contains(.sendPing))
    harness.send(.pong)
    #expect(harness.clock.deadline(of: .ping) == harness.clock.now + .seconds(120))
    #expect(harness.advance(by: .seconds(120)).contains(.sendPing))
    let dead = harness.advance(by: .seconds(15))
    #expect(dead.contains(.close(code: 1000)))
    #expect(dead.contains(.down))
    #expect(harness.reconnectDelay != nil)
  }

  /// A ping can come while a relay sends all the missed posts, and its answer only after them.
  @Test func aRelayThatIsStillSendingDoesNotHaveToAnswerThePing() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.opened)
    #expect(harness.advance(by: .seconds(120)).contains(.sendPing))
    _ = harness.advance(by: .seconds(5))
    harness.send(.heard)
    #expect(!harness.advance(by: .seconds(10)).contains(.down))
    #expect(harness.clock.deadline(of: .ping) == .seconds(240))
    #expect(harness.advance(to: .seconds(240)).contains(.sendPing))
    #expect(harness.advance(by: .seconds(15)).contains(.down))
  }

  @Test func resetBackoffStartsOverAtOnce() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(code: nil))
    for _ in 0..<5 { _ = harness.failNextAttempt() }
    let reset = harness.send(.resetBackoff)
    #expect(reset.contains(.unsuppressed))
    #expect(reset.contains(.failing(false)))
    #expect(reset.contains(.open))
    #expect(harness.machine.failures == 0)
  }
}

struct PoolOutageTests {
  static let relays = ["wss://a.example", "wss://b.example", "wss://c.example"].map(RelayURL.init)

  @Test func mostRelaysFailingIsAnOutageAndThePathReturnResetsThem() {
    var machine = PoolOutageMachine()
    for relay in Self.relays { _ = machine.handle(.relayAdded(relay), now: .zero) }
    #expect(machine.handle(.relayFailing(Self.relays[0], true), now: .zero).isEmpty)
    #expect(machine.handle(.relayFailing(Self.relays[1], true), now: .zero) == [.schedule(at: .seconds(5))])
    #expect(machine.handle(.holdEnded, now: .seconds(5)) == [.outageBegan])
    #expect(
      machine.handle(.networkPath(available: true), now: .seconds(6))
        == [.outageEnded, .resetBackoff([Self.relays[0], Self.relays[1]])])
    #expect(!machine.inOutage)
  }

  @Test func oneFailingRelayIsNotAnOutage() {
    var machine = PoolOutageMachine()
    for relay in Self.relays { _ = machine.handle(.relayAdded(relay), now: .zero) }
    _ = machine.handle(.relayFailing(Self.relays[2], true), now: .zero)
    #expect(machine.handle(.networkPath(available: true), now: .zero).isEmpty)
    #expect(machine.handle(.networkPath(available: false), now: .zero).isEmpty)
  }

  /// What is said ends with the relays that are open again, but as long as one has not proved healthy, a path that
  /// comes back still lets those start over.
  @Test func anOpenRelayIsNotDownThoughItStillCountsAsFailing() {
    var machine = PoolOutageMachine()
    for relay in Self.relays { _ = machine.handle(.relayAdded(relay), now: .zero) }
    for relay in Self.relays { _ = machine.handle(.relayFailing(relay, true), now: .zero) }
    #expect(machine.handle(.holdEnded, now: .seconds(5)) == [.outageBegan])
    #expect(machine.handle(.relayOpen(Self.relays[0], true), now: .seconds(6)).isEmpty)
    #expect(machine.handle(.relayOpen(Self.relays[1], true), now: .seconds(7)) == [.outageEnded])
    for relay in Self.relays[..<2] { _ = machine.handle(.relayFailing(relay, false), now: .seconds(40)) }
    #expect(
      machine.handle(.networkPath(available: true), now: .seconds(50)) == [.resetBackoff([Self.relays[2]])])
  }
}
