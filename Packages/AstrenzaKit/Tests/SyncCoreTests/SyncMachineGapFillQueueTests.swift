import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A fill's queue keeps to what the machine knows when each piece goes out (decision 0002, "Gap load"): a piece waiting
/// in the queue asks only the authors still missing then.
struct SyncMachineGapFillQueueTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests
  typealias Pieces = SyncMachineGapFillPiecesTests

  // MARK: - A waiting piece asks what is still missing

  /// One open relay. Author 0 has no coverage, so its resume pages the whole window; author 1 covered the window's newer
  /// half. A tap on the window's gap queues author 0's newer half, then both authors' older half. The resume finishes
  /// (a `finish` hint) and its coverage is confirmed before the fill's first piece ends: the older half then asks
  /// author 1 alone. When the resume's coverage write fails, author 0 is still missing there and asked.
  @Test(arguments: [false, true])
  func aWaitingPieceAsksOnlyTheAuthorsStillMissing(failedWrite: Bool) throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let start = Fix.now - Fix.config.initialWindow
    let middle = start + 1800
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, middle...Fix.now)]))))
    let resume = Set(driver.pending.keys)
    try #require(!resume.isEmpty, "no resume pages")
    driver.send(.fillGap(GapFillRequest(start...(Fix.now - 1))))
    let piece = try #require(Set(driver.pending.keys).subtracting(resume).first)
    #expect(driver.pending[piece]?.spec.filters.allSatisfy { Pieces.names($0, 0) && !Pieces.names($0, 1) } == true)
    driver.failsCoverage = { _ in failedWrite }
    while let id = driver.pending.keys.filter({ $0 != piece }).min(by: { $0.description < $1.description }) {
      driver.answer(id, ends: driver.pending[id]?.spec.filters.map { _ in .eose(hints: [.finish]) })
    }
    #expect(driver.machine.ranges.values.allSatisfy { $0.purpose == .gap }, "the resume did not end")
    driver.failsCoverage = { _ in false }
    let sent = driver.commands.count
    Pieces.answerAll(&driver, on: Fix.relayA)
    let older = Pieces.fetches(driver, after: sent).filter { $0.1.since == start }
    #expect(!older.isEmpty, "the older half was not asked")
    #expect(older.allSatisfy { Pieces.names($0.1, 1) }, "author 1 not asked where it is missing")
    #expect(older.contains { Pieces.names($0.1, 0) } == failedWrite, "author 0 asked: \(!failedWrite)")
  }

  // MARK: - An empty one-second piece

  /// Author 0 covered the range but one second in its middle; author 1 none of it. The fill's middle piece is that
  /// second for both, and the relay holds nothing. One empty answer over one second proves nothing: each planner piece
  /// of that second asks it twice before author 0 is covered there.
  @Test func anEmptyOneSecondPieceIsAskedTwiceBeforeItCounts() throws {
    let second = Pieces.middle
    var driver = Pieces.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]],
      covered: [
        .init(0, Fix.relayA, Pieces.range.lowerBound...(second - 1)),
        .init(0, Fix.relayA, (second + 1)...Pieces.range.upperBound),
      ])
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let classes = try #require(driver.machine.ranges.values.first?.pager.pieces.count)
    Pieces.answerAll(&driver, on: Fix.relayA)
    let asked = Pieces.fetches(driver, after: sent).filter { $0.1.since == second && $0.1.until == second }
    var perClass: [[Int]: Int] = [:]
    for (_, filter) in asked { perClass[filter.kinds ?? [], default: 0] += 1 }
    #expect(perClass.count == classes)
    #expect(perClass.values.allSatisfy { $0 >= 2 }, "\(perClass)")
    #expect(Self.covered(driver, 0, at: second), "two empty answers did not complete the second")
  }

  /// Author 0's one missing second is the range's newest, so its piece goes first, under a page count that ends after
  /// the second's first empty answers: the second stays a hole for author 0.
  @Test func anEmptyOneSecondPieceCutByThePageCountStaysAHole() throws {
    let second = Pieces.range.upperBound
    let table = [0: [Fix.relayA], 1: [Fix.relayA]]
    let covered: [Absence.Covered] = [.init(0, Fix.relayA, Pieces.range.lowerBound...(second - 1))]
    var probe = Pieces.driver(table, covered: covered)
    probe.send(.fillGap(GapFillRequest(Pieces.range)))
    var config = Fix.config
    config.gapPages = try #require(probe.machine.ranges.values.first?.pager.pieces.count)
    var driver = Pieces.driver(table, covered: covered, config: config)
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    Pieces.answerAll(&driver, on: Fix.relayA)
    #expect(!Self.covered(driver, 0, at: second), "one empty answer completed the second")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .cutByBudget)
  }

  static func covered(_ driver: SyncDriver, _ author: Int, at second: Int64) -> Bool {
    driver.machine.coverage.covered(Fix.authors[author].publicKey, on: Fix.relayA).contains { $0.contains(second) }
  }

  // MARK: - The fill's time on a relay

  /// The fill's time on relay A runs out at 120 s. Retention is asked for while the first piece pages; that piece
  /// completes at 119 s and the next waits for retention, which finishes at 121 s: the next piece never goes out, and
  /// the relay's part of the fill ends cut by time.
  @Test func aHeldPieceWhoseTimeRanOutAsksNothing() throws {
    var config = Fix.config
    config.gapTimeLimit = .seconds(120)
    var driver = Pieces.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(1, Fix.relayA, Pieces.middle...Pieces.range.upperBound)],
      config: config)
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    driver.send(.requestRetention)
    driver.now = .zero + .seconds(119)
    Pieces.answerAll(&driver, on: Fix.relayA)
    try #require(driver.machine.held.count == 1, "the next piece does not wait for retention")
    try #require(driver.commands.contains(.runRetention))
    driver.now = .zero + .seconds(121)
    let sent = driver.commands.count
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(Pieces.fetches(driver, after: sent).isEmpty, "the piece went out after the fill's time")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .cutByTime)
    #expect(driver.machine.fillQueues.isEmpty && driver.machine.ranges.isEmpty)
  }

  /// The first piece's last answer is handled at 121 s, before the timer of 120 s: the next piece never goes out.
  @Test func theNextPieceAfterTheFillsTimeAsksNothing() throws {
    var driver = Pieces.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(1, Fix.relayA, Pieces.middle...Pieces.range.upperBound)])
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    let first = try #require(driver.pending.keys.first)
    driver.answer(first)
    driver.now = .zero + driver.machine.config.gapTimeLimit + .seconds(1)
    let sent = driver.commands.count
    Pieces.answerAll(&driver, on: Fix.relayA)
    #expect(!Pieces.fetches(driver, after: sent).contains { Pieces.names($0.1, 1) }, "the next piece went out")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .cutByTime)
  }

  // MARK: - A one-slot relay's stream

  /// Relay A allows one subscription, so its stream yields to the backfill's pieces. Retention is asked for while the
  /// first piece pages, so the second waits for it; then the path turns metered, which stops the backfill and drops the
  /// waiting piece. Nothing pages on relay A any more: its stream goes out again, as after a queue's last piece.
  @Test func aDroppedWaitingPieceLetsTheStreamGoOutAgain() throws {
    var config = Fix.config
    config.initialWindow = 6 * 3600
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.meteredPath(false))
    driver.send(
      .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxSubscriptions: 1))))
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 100, step: 200) + Fix.notes(1, count: 100, step: 200)
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, (Fix.now - 3 * 3600)...(Fix.now - 2 * 3600))]))))
    var asked = false
    while driver.machine.held.isEmpty,
      let id = driver.pending.keys.min(by: { $0.description < $1.description })
    {
      let fill = driver.machine.backfill?.fill
      let queued = driver.machine.fillQueues.values.contains { queue in
        fill.map { queue.fills.contains($0) } == true && !queue.waiting.isEmpty
      }
      if !asked, queued {
        asked = true
        driver.send(.requestRetention)
      }
      driver.answer(id)
    }
    try #require(asked, "the backfill paged no queue of several pieces")
    try #require(driver.machine.held.contains { $0.queue != nil }, "no piece waits for retention")
    try #require(driver.machine.relays[Fix.relayA]?.live == nil, "the stream did not yield to the pieces")
    let sent = driver.commands.count
    driver.send(.meteredPath(true))
    #expect(driver.machine.held.isEmpty)
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "relay A's stream did not go out again")
    let streams = driver.commands[sent...].filter {
      if case .submit(Fix.relayA, let spec) = $0 { spec.mode == .stream } else { false }
    }
    #expect(streams.count == 1, "\(streams.count) streams sent")
  }

  // MARK: - Rate limits

  /// The fill's REQs on relay A go through the relay's request machine. The relay closes the first `rate-limited` with
  /// a delay of 60 s: the transport sends it again after the delay, and the fill completes there.
  @Test func aRateLimitedRequestIsInTheFillsStopLog() throws {
    var driver = Pieces.driver([0: [Fix.relayA]])
    var transport = RequestMachine()
    var clock = Instant.zero
    _ = transport.handle(.information(RelayInformation()), now: clock)
    _ = transport.handle(.connected, now: clock)
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    var limited = false
    var rounds = 0
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }), rounds < 20 {
      rounds += 1
      guard let spec = driver.pending.removeValue(forKey: id)?.spec else { break }
      var out = transport.handle(.submit(spec), now: clock)
      for subscription in Self.requests(out) {
        if !limited {
          limited = true
          let reason = RelayReason("rate-limited: slow down", params: "60000")
          let closed = RelayMessage.closed(subscriptionID: subscription, reason: reason)
          Self.forward(transport.handle(.received(closed), now: clock), &driver)
          let later = clock + .seconds(60)
          clock = later
          driver.now = later
          out = transport.handle(.timer(.retry), now: clock)
          #expect(Self.requests(out) == [subscription], "the transport did not send it again")
        }
        let eose = RelayMessage.eose(subscriptionID: subscription, hints: nil)
        Self.forward(transport.handle(.received(eose), now: clock), &driver)
      }
    }
    try #require(limited)
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .complete)
    #expect(
      driver.machine.gapStops.rateLimits(of: fill)[Fix.relayA]
        == RateLimit(relayDelay: .seconds(60), wait: .seconds(60)))
  }

  static func requests(_ commands: [RequestCommand]) -> [String] {
    commands.compactMap { if case .send(.req(let subscription, _)) = $0 { subscription } else { nil } }
  }

  /// What the shell hands the sync machine of the transport's commands for relay A.
  static func forward(_ commands: [RequestCommand], _ driver: inout SyncDriver) {
    for command in commands {
      switch command {
      case .finished(let id, let outcome):
        driver.send(.events(Fix.relayA, id, [], unstored: []))
        driver.send(.finished(Fix.relayA, id, outcome))
      case .rateLimited(let id, let limit): driver.send(.rateLimited(Fix.relayA, id, limit))
      default: continue
      }
    }
  }
}
