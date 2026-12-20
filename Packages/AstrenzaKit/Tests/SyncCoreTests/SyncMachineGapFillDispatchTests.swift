import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// What a fill's piece asks when it goes out (decision 0002, "Gap load"): planned work that starts later, a waiting
/// piece or a range paged again under a new pager, is cut again on the coverage the fill reads then, so no author is
/// asked over a stretch that coverage holds.
struct SyncMachineGapFillDispatchTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests
  typealias Pieces = SyncMachineGapFillPiecesTests

  static let start = Fix.now - Fix.config.initialWindow
  static let middle = start + 1800
  /// The second of author 0's note the store fails to write.
  static let unstoredSecond = start + 900

  // MARK: - A waiting piece cut again

  /// One open relay. Author 0 has no coverage, so its resume pages the whole window; author 1 covered the window's newer
  /// half. A tap on the window's gap queues author 0's newer half, then both authors' older half. The resume finishes
  /// with a `finish` hint, but the store fails to write author 0's note in the older half, so its claim is cut above
  /// that note, and is confirmed before the fill's first piece ends. The older half then asks author 1 alone above the
  /// note's second and both authors from it down, newer first, each under its own recorded shape. When the resume's
  /// coverage write fails, author 0 is missing over all of the older half, which asks both authors as planned.
  @Test(arguments: [false, true])
  func aWaitingPieceIsCutAgainWhereTheCoverageNowEnds(failedWrite: Bool) throws {
    let note = Fix.authors[0].sign(createdAt: Self.unstoredSecond, kind: 1, content: "sync note unstored")
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.relayEvents[Fix.relayA] = [note]
    driver.unstored = [note.id]
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, Self.middle...Fix.now)]))))
    let resume = Set(driver.pending.keys)
    try #require(!resume.isEmpty, "no resume pages")
    driver.send(.fillGap(GapFillRequest(Self.start...(Fix.now - 1))))
    let piece = try #require(Set(driver.pending.keys).subtracting(resume).first)
    driver.failsCoverage = { _ in failedWrite }
    while let id = driver.pending.keys.filter({ $0 != piece }).min(by: { $0.description < $1.description }) {
      driver.answer(id, ends: driver.pending[id]?.spec.filters.map { _ in .eose(hints: [.finish]) })
    }
    try #require(driver.machine.ranges.values.allSatisfy { $0.purpose == .gap }, "the resume did not end")
    driver.failsCoverage = { _ in false }
    let sent = driver.commands.count
    Pieces.answerAll(&driver, on: Fix.relayA)
    let older = Pieces.fetches(driver, after: sent).filter { ($0.1.since ?? .max) < Self.middle }
    let above = older.filter { $0.1.since == Self.unstoredSecond + 1 }
    let below = older.filter { $0.1.since == Self.start }
    #expect(above.count + below.count == older.count, "a piece of the older half starts elsewhere")
    #expect(!below.isEmpty, "the older half's oldest stretch was not asked")
    #expect(below.allSatisfy { Pieces.names($0.1, 0) && Pieces.names($0.1, 1) })
    let shapes = Set(
      driver.commands[sent...].compactMap { command -> Set<PublicKey>? in
        if case .recordFilterShape(Fix.relayA, let shape) = command { Set(shape.authors ?? []) } else { nil }
      })
    let alone: Set<PublicKey> = [Fix.authors[1].publicKey]
    if failedWrite {
      #expect(above.isEmpty, "author 0's stretch was cut where its unconfirmed claim ends")
      #expect(below.allSatisfy { ($0.1.until ?? .max) <= Self.middle - 1 })
      #expect(!shapes.contains(alone))
    } else {
      #expect(!above.isEmpty, "the stretch above the unstored note was not asked for author 1 alone")
      #expect(above.allSatisfy { !Pieces.names($0.1, 0) && Pieces.names($0.1, 1) }, "author 0 asked again")
      #expect(above.allSatisfy { ($0.1.until ?? .max) <= Self.middle - 1 })
      #expect(below.allSatisfy { ($0.1.until ?? .max) <= Self.unstoredSecond }, "author 0 asked above its coverage")
      let first = try #require(older.first)
      #expect(first.1.since == Self.unstoredSecond + 1, "the older half's newer piece did not go first")
      #expect(shapes.contains(alone), "no shape recorded for author 1 alone")
    }
  }

  // MARK: - A range paged again

  enum PagedAgain: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The relay's session was replaced.
    case session
    /// The relay's limits changed under the pager.
    case limits

    var testDescription: String { rawValue }
  }

  /// One open relay. Author 0 has no coverage; author 1 covered the window's newer half. A tap on the older half pages
  /// both authors there as one piece, while author 0's resume pages the whole window; the resume completes and is
  /// confirmed. Then the piece is paged again under a new pager: it asks author 1 alone, and records its shape alone.
  @Test(arguments: PagedAgain.allCases)
  func aRangePagedAgainAsksOnlyTheAuthorsStillMissing(_ again: PagedAgain) throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, Self.middle...Fix.now)]))))
    let resume = Set(driver.pending.keys)
    try #require(!resume.isEmpty, "no resume pages")
    driver.send(.fillGap(GapFillRequest(Self.start...(Self.middle - 1))))
    let piece = try #require(Set(driver.pending.keys).subtracting(resume).first)
    try #require(driver.pending[piece]?.spec.filters.allSatisfy { Pieces.names($0, 0) && Pieces.names($0, 1) } == true)
    for id in resume.sorted(by: { $0.description < $1.description }) {
      driver.answer(id, ends: driver.pending[id]?.spec.filters.map { _ in .eose(hints: [.finish]) })
    }
    try #require(driver.machine.ranges.values.allSatisfy { $0.purpose == .gap }, "the resume did not end")
    let sent = driver.commands.count
    switch again {
    case .session:
      driver.send(.sessionReplaced(Fix.relayA))
    case .limits:
      driver.send(
        .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxLimit: 3))))
      driver.answer(piece)
    }
    let asked = Pieces.fetches(driver, after: sent).filter { $0.1.since == Self.start }
    #expect(!asked.isEmpty, "the range was not paged again")
    #expect(asked.allSatisfy { !Pieces.names($0.1, 0) && Pieces.names($0.1, 1) }, "author 0 asked again")
    let shapes = driver.commands[sent...].compactMap { command -> Set<PublicKey>? in
      if case .recordFilterShape(Fix.relayA, let shape) = command { Set(shape.authors ?? []) } else { nil }
    }
    #expect(shapes == [[Fix.authors[1].publicKey]], "\(shapes.count) shapes")
  }
}

// MARK: - The fill's time inside a range

extension SyncMachineGapFillDispatchTests {
  enum LateAnswer: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The first planner part's last answer (a `finish` hint) with pages left: the next part would start.
    case nextPart
    /// The first answer, empty: the pager would ask for its confirmation below the boundary.
    case confirmation

    var testDescription: String { rawValue }
  }

  /// One piece of six authors on a relay whose messages hold only some of them, so it pages in several planner parts.
  /// Its first answer is handled after the fill's time on the relay ran out and before the timer: no new request goes
  /// out, and the relay's part of the fill ends cut by time.
  @Test(arguments: LateAnswer.allCases)
  func noRequestGoesOutAfterTheFillsTime(_ late: LateAnswer) throws {
    let table = Dictionary(uniqueKeysWithValues: (0..<6).map { ($0, [Fix.relayA]) })
    var driver = Pieces.driver(table, information: RelayInformation(maxMessageLength: 400))
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    let range = try #require(driver.machine.ranges.values.first)
    try #require(range.pager.pieces.count > 1, "one planner part: no next part to start")
    let first = try #require(driver.pending.keys.first)
    try #require(driver.pending.count == 1)
    driver.now = .zero + driver.machine.config.gapTimeLimit + .seconds(1)
    let sent = driver.commands.count
    let hints: [EOSEHint]? = late == .nextPart ? [.finish] : nil
    driver.answer(first, ends: [.eose(hints: hints)])
    #expect(Pieces.fetches(driver, after: sent).isEmpty, "a request went out after the fill's time")
    #expect(driver.machine.gapStops.ends(of: fill)[Fix.relayA] == .cutByTime)
    #expect(driver.machine.ranges.isEmpty && driver.machine.fillQueues.isEmpty)
    if late == .nextPart {
      let top = driver.recorded.filter { $0.relay == Fix.relayA && $0.since >= Pieces.range.lowerBound }
      #expect(top.count <= 1, "more than the answered part's top was recorded")
    }
  }
}

// MARK: - Held work and a one-slot relay's stream

extension SyncMachineGapFillDispatchTests {
  static func isStream(_ command: SyncCommand) -> Bool {
    if case .submit(Fix.relayA, let spec) = command { spec.mode == .stream } else { false }
  }

  /// Relay A allows one subscription. A tap pages two pieces; while the last one pages, retention is asked for and the
  /// relay's limits change, so its next answer pages it again under a new pager, held for retention. The stream waits
  /// for that held piece too: from the fill's first piece to its end it is cancelled once and sent once, after the
  /// last piece.
  @Test func aHeldLastPieceKeepsTheStreamWaiting() throws {
    var driver = Pieces.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(1, Fix.relayA, Pieces.middle...Pieces.range.upperBound)],
      information: RelayInformation(maxSubscriptions: 1))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live, "no live stream before the fill")
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Pieces.range)))
    let fill = driver.machine.fills
    let first = try #require(driver.machine.ranges.keys.first)
    while driver.machine.ranges[first] != nil, let id = driver.pending.keys.min(by: { $0.description < $1.description })
    {
      driver.answer(id)
    }
    let last = try #require(driver.machine.ranges.values.first, "the last piece did not start")
    try #require(last.since == Pieces.range.lowerBound)
    driver.send(.requestRetention)
    driver.send(
      .relayStatus(
        Fix.relayA,
        SyncDriver.status(.open, information: RelayInformation(maxSubscriptions: 1, maxLimit: 3))))
    let page = try #require(driver.pending.keys.first)
    driver.answer(page)
    try #require(driver.machine.held.contains { $0.queue != nil }, "the last piece is not held for retention")
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream went out while the last piece waits")
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    Pieces.answerAll(&driver, on: Fix.relayA)
    #expect(!driver.machine.isFilling(fill))
    let after = driver.commands[sent...]
    let cancels = after.filter { $0 == .cancel(Fix.relayA, live) || Pieces.isLiveCancel($0, driver) }
    let streams = after.filter(Self.isStream)
    #expect(cancels.count == 1, "\(cancels.count) stream cancels")
    #expect(streams.count == 1, "\(streams.count) stream submits")
    let lastFetch = after.lastIndex { if case .submit(_, let spec) = $0 { spec.mode == .fetch } else { false } }
    let stream = after.firstIndex(where: Self.isStream)
    #expect((stream ?? 0) > (lastFetch ?? .max), "the stream went out before the last piece's page")
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "no stream after the fill")
  }

  /// Relay A allows one subscription, so its stream yields to the backfill's pieces. Retention is asked for while the
  /// backfill pages, so its next piece waits for it; a tap then stops the backfill (its held piece is dropped) and its
  /// own piece waits for retention too. The stream waits for the tap's held piece: it is not sent at the drop only to be
  /// cancelled when that piece starts, but once, after the tap's last page.
  @Test func anotherFillsHeldPieceKeepsTheStreamWaiting() throws {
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
    try #require(driver.machine.held.contains { $0.queue != nil }, "no backfill piece waits for retention")
    try #require(driver.machine.relays[Fix.relayA]?.live == nil, "the stream did not yield to the pieces")
    let sent = driver.commands.count
    // Below the backfill's held piece, so the tap's one piece is held on its own and its queue has nothing waiting.
    driver.send(.fillGap(GapFillRequest((Fix.now - 6 * 3600)...(Fix.now - 3 * 3600 - 1))))
    let tap = driver.machine.fills
    try #require(driver.machine.held.contains { $0.fills == [tap] }, "the tap's piece does not wait for retention")
    try #require(!driver.machine.held.contains { $0.fills != [tap] }, "the backfill's piece was not dropped")
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream went out while the tap's piece waits")
    // The backfill does not page again after the tap (a metered path), so the tap's pieces are the only paging left.
    driver.send(.meteredPath(true))
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    while driver.machine.isFilling(tap), let id = driver.pending.keys.min(by: { $0.description < $1.description }) {
      driver.answer(id)
    }
    #expect(!driver.machine.isFilling(tap), "the tap did not end")
    let during = driver.commands[sent...]
    let lastFetch = during.lastIndex { if case .submit(_, let spec) = $0 { spec.mode == .fetch } else { false } }
    let streams = during.indices.filter { Self.isStream(during[$0]) }
    #expect(!during.contains { Pieces.isLiveCancel($0, driver) }, "the stream was cancelled during the tap")
    #expect(streams.allSatisfy { $0 > (lastFetch ?? .max) }, "the stream went out before the tap's last page")
    #expect(streams.count == 1, "\(streams.count) stream submits")
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "no stream after the tap")
  }
}
