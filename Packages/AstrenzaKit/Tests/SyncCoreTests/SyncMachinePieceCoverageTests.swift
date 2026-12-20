import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A range that stops part way records the top each planner piece fetched for that piece's own authors (decision 0002,
/// "Coverage per author"): one piece that lost its answer costs only its authors. The rules of a partial range stay:
/// only pages that ended with EOSE count, a piece claims nothing until it answered one, and a refusal, an `auth` hint
/// or a resume that went silent records nothing.
struct SyncMachinePieceCoverageTests {
  typealias Fix = SyncFixtures

  /// Small enough that four authors split into several pieces.
  static let small = RelayInformation(maxMessageLength: 260)
  static let authors = [0, 1, 2, 3]
  static let older = (Fix.now - 3 * 3600)...(Fix.now - 3601)

  /// Four authors on relay A, covered over the window so the start pages nothing, and a fill of the three hours before
  /// it, split into pieces. Nothing is answered.
  static func fill(config: SyncConfig = Fix.config) throws -> (SyncDriver, SyncRange) {
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: small)))
    var coverage = CoverageSnapshot(kinds: SyncConfig().kinds)
    var table: [Int: [RelayURL]] = [:]
    for author in authors {
      table[author] = [Fix.relayA]
      coverage.record(
        CoverageInterval(
          relay: Fix.relayA, shape: Filter(authors: [Fix.authors[author].publicKey], kinds: SyncConfig().kinds).shape,
          since: Fix.now - 3600, until: Fix.now))
    }
    driver.send(.start(Fix.setup(table, coverage: coverage)))
    #expect(driver.machine.ranges.isEmpty, "the window is covered: the start pages nothing")
    driver.send(.fillGap(GapFillRequest(older)))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.pager.pieces.count >= 2)
    return (driver, range)
  }

  static func pieceAuthors(_ range: SyncRange, _ piece: Int) -> Set<PublicKey> {
    Set(range.pager.pieces[piece].filter.authors ?? [])
  }

  /// Notes by every author of `piece`, one every `step` seconds over the fill's three hours.
  static func notes(_ range: SyncRange, piece: Int, step: Int64) -> [Event] {
    let count = Int((older.upperBound - older.lowerBound) / step)
    return pieceAuthors(range, piece).flatMap { author in
      let index = Fix.authors.firstIndex { $0.publicKey == author } ?? 0
      return Fix.notes(index, count: count, newest: older.upperBound - 5, step: step)
    }
  }

  static func pending(_ driver: SyncDriver, _ range: SyncRange, piece: Int) -> RequestID? {
    driver.pending.keys.sorted { $0.description < $1.description }.first {
      driver.machine.owners[$0] == .page(range: range.id, piece: piece)
    }
  }

  /// Events of the relay inside a recorded interval, by an author its shape names, that the store does not hold: what
  /// coverage must never claim.
  static func unsound(_ intervals: [CoverageInterval], _ driver: SyncDriver) -> [Event] {
    intervals.flatMap { interval in
      (driver.relayEvents[interval.relay] ?? []).filter { event in
        (interval.shape.authors ?? []).contains(event.pubkey)
          && (interval.since...interval.until).contains(event.createdAt) && !driver.stored.contains(event.id)
      }
    }
  }

  // MARK: - Mutants

  /// A piece claiming authors outside its shape: each interval also names an author of another piece.
  static func widened(_ range: SyncRange) -> [CoverageInterval] {
    let all = range.pager.filter.authors ?? []
    return SyncMachine.fetchedTops(of: range).map { top in
      let named = top.shape.authors ?? []
      let extra = all.first { !named.contains($0) }.map { [$0] } ?? []
      return CoverageInterval(
        relay: top.relay, shape: Filter(authors: named + extra, kinds: range.pager.filter.kinds).shape,
        since: top.since, until: top.until)
    }
  }

  /// Recording every piece when one lost its answer: the range's whole shape from the answered pieces' bound.
  static func wholeRelay(_ range: SyncRange) -> [CoverageInterval] {
    let tops = SyncMachine.fetchedTops(of: range)
    guard let since = tops.map(\.since).max(), let until = tops.first?.until else { return [] }
    return [CoverageInterval(relay: range.relay, shape: range.pager.filter.shape, since: since, until: until)]
  }

  // MARK: - Tests

  /// Piece 0 pages to the end; another piece's connection goes away before it answered: piece 0's authors record the
  /// whole fill, the others nothing.
  @Test func aFillWhosePieceLostItsAnswerRecordsTheOtherPiece() throws {
    var (driver, range) = try Self.fill()
    driver.relayEvents[Fix.relayA] = Self.notes(range, piece: 0, step: 300) + Self.notes(range, piece: 1, step: 300)
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    let before = try #require(driver.machine.ranges[range.id])
    driver.answer(try #require(Self.pending(driver, range, piece: 1)), ends: [.interrupted])
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.gapStops.stops(of: driver.machine.fills) == [.stalled(.unreachable)])
    #expect(driver.recorded.map { $0.since...$0.until } == [Self.older])
    #expect(Set(driver.recorded.flatMap { $0.shape.authors ?? [] }) == Self.pieceAuthors(range, 0))
    #expect(Self.unsound(driver.recorded, driver).isEmpty)
    let gaps = driver.machine.gaps(in: Self.older)
    for author in Self.authors.map({ Fix.authors[$0].publicKey }) {
      #expect((gaps.missing[author] == nil) == Self.pieceAuthors(range, 0).contains(author))
    }
    #expect(SyncMachine.fetchedTops(of: before) == driver.recorded)
    #expect(!Self.unsound(Self.widened(before), driver).isEmpty, "a piece claiming another piece's author")
    #expect(!Self.unsound(Self.wholeRelay(before), driver).isEmpty, "every piece recorded for the lost one")
  }

  /// A fill pages its planned pieces one after another under one page count: piece 0 completes, and the budget ends
  /// the fill in piece 1. Piece 0's authors record the whole fill, piece 1's down to that piece's oldest event.
  @Test func eachPieceRecordsItsOwnDepth() throws {
    var config = Fix.config
    config.gapPages = 10
    var (driver, range) = try Self.fill(config: config)
    // Piece 0's authors post every twenty minutes, piece 1's every minute: piece 0 completes in a few pages, and what
    // the count leaves reaches into piece 1 only part of the way.
    driver.relayEvents[Fix.relayA] = Self.notes(range, piece: 0, step: 1200) + Self.notes(range, piece: 1, step: 60)
    var before = try #require(driver.machine.ranges[range.id])
    while let id = Self.pending(driver, range, piece: 0) {
      #expect(Self.pending(driver, range, piece: 1) == nil, "one planned REQ at a time")
      driver.answer(id)
    }
    while let id = Self.pending(driver, range, piece: 1) {
      before = try #require(driver.machine.ranges[range.id])
      driver.answer(id)
    }
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.machine.gapStops.stops(of: driver.machine.fills) == [.stalled(.pageBudget)])
    #expect(before.pager.pieces[0].status == .done)
    let fetched = (driver.relayEvents[Fix.relayA] ?? []).filter {
      Self.pieceAuthors(range, 1).contains($0.pubkey) && driver.stored.contains($0.id)
    }
    let deep = try #require(fetched.map(\.createdAt).min())
    #expect(deep > Self.older.lowerBound + 60, "the budget cut piece 1")
    let parts = Dictionary(
      driver.recorded.map { (Set($0.shape.authors ?? []), $0.since...$0.until) },
      uniquingKeysWith: { first, _ in first })
    #expect(parts[Self.pieceAuthors(range, 0)] == Self.older)
    #expect(parts[Self.pieceAuthors(range, 1)] == (deep + 1)...Self.older.upperBound)
    #expect(parts.count == 2)
    #expect(Self.unsound(driver.recorded, driver).isEmpty)
  }

  /// A piece that answered one page with fewer events than the limit, its confirmation lost: its authors are covered
  /// down to the oldest event of that page, never to the range's start.
  @Test func fewerEventsThanTheLimitProveNothingBelowThem() throws {
    var (driver, range) = try Self.fill()
    let sparse = Array(Self.notes(range, piece: 1, step: 3600).prefix(2))
    driver.relayEvents[Fix.relayA] = Self.notes(range, piece: 0, step: 300) + sparse
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    driver.answer(try #require(Self.pending(driver, range, piece: 1)))
    let confirmation = try #require(Self.pending(driver, range, piece: 1))
    driver.answer(confirmation, ends: [.interrupted])
    let oldest = try #require(sparse.map(\.createdAt).min())
    for author in Self.pieceAuthors(range, 1) {
      #expect(driver.machine.coverage.covered(author, on: Fix.relayA).first?.lowerBound == oldest + 1)
    }
    // Events the relay holds below that page but never sent: had the page proved the range, they would be claimed.
    let hidden = Self.pieceAuthors(range, 1).compactMap { author in
      Fix.authors.firstIndex { $0.publicKey == author }.map {
        Fix.authors[$0].sign(createdAt: Self.older.lowerBound + 10, kind: 1, content: "hidden")
      }
    }
    driver.relayEvents[Fix.relayA, default: []] += hidden
    #expect(Self.unsound(driver.recorded, driver).isEmpty)
  }

  /// With a kind outside the notes' class, each author is in two pieces: one that answered fully and one whose
  /// connection went away first. The author claims nothing, since nothing is known about its other kinds.
  @Test func anAuthorWithAPieceThatLostItsAnswerClaimsNothing() throws {
    var config = Fix.config
    config.kinds = [1, 5, 6, 7]
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    var coverage = CoverageSnapshot(kinds: config.kinds)
    coverage.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [Fix.authors[0].publicKey], kinds: config.kinds).shape,
        since: Fix.now - 3600, until: Fix.now))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    driver.send(.fillGap(GapFillRequest(Self.older)))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.pager.pieces.map { $0.filter.kinds ?? [] } == [[1, 5, 6], [7]])
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 20, newest: Self.older.upperBound - 5, step: 300)
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    #expect(range.pager.pieces.count == 2)
    driver.answer(try #require(Self.pending(driver, range, piece: 1)), ends: [.interrupted])
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.recorded.isEmpty, "\(driver.recorded)")
  }

  /// The author's notes piece completes and its reactions piece, paged after it, answers one page before the time
  /// limit stops the fill: the author is covered down to the shallower bound, the reactions piece's.
  @Test func anAuthorInTwoPiecesTakesTheShallowerDepth() throws {
    var config = Fix.config
    config.kinds = [1, 5, 6, 7]
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    var coverage = CoverageSnapshot(kinds: config.kinds)
    coverage.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [Fix.authors[0].publicKey], kinds: config.kinds).shape,
        since: Fix.now - 3600, until: Fix.now))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    driver.send(.fillGap(GapFillRequest(Self.older)))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.pager.pieces.map { $0.filter.kinds ?? [] } == [[1, 5, 6], [7]])
    // Notes every twenty minutes, reactions every minute: the notes complete, one page of reactions does not.
    let newest = Self.older.upperBound - 5
    driver.relayEvents[Fix.relayA] =
      Fix.notes(0, count: 9, newest: newest, step: 1200)
      + (0..<100).map { Fix.authors[0].sign(createdAt: newest - Int64($0) * 60, kind: 7, content: "+") }
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    driver.answer(try #require(Self.pending(driver, range, piece: 1)))
    let before = try #require(driver.machine.ranges[range.id])
    #expect(before.pager.pieces[0].status == .done)
    let reactions = try #require(before.pager.pieces[1].oldest)
    driver.send(.timer(.range(range.id)))
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.recorded.map { $0.since...$0.until } == [(reactions + 1)...Self.older.upperBound])
    #expect(Self.unsound(driver.recorded, driver).isEmpty)
  }

  /// A part's shape is stored before its coverage, so a launch that loads the coverage from the store sees it.
  @Test func aPartsShapeIsStoredWithItsCoverage() throws {
    var (driver, range) = try Self.fill()
    driver.relayEvents[Fix.relayA] = Self.notes(range, piece: 0, step: 300) + Self.notes(range, piece: 1, step: 300)
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    driver.answer(try #require(Self.pending(driver, range, piece: 1)), ends: [.interrupted])
    func load(_ commands: [SyncCommand]) throws -> CoverageSnapshot {
      var store = InMemoryStore()
      for command in commands {
        switch command {
        case .recordFilterShape(let relay, let shape):
          store.recordFilterShape(shape, relay: relay, account: Fix.account)
        case .recordCompleted(let interval): store.recordCompleted(interval, account: Fix.account)
        default: continue
        }
      }
      return try CoverageSnapshot.load(
        from: store, account: Fix.account, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    }
    let loaded = try load(driver.commands)
    for author in Self.pieceAuthors(range, 0) {
      #expect(loaded.covered(author, on: Fix.relayA).contains(Self.older))
    }
    let withoutShapes = try load(
      driver.commands.filter { command in
        if case .recordFilterShape(_, let shape) = command { shape == range.pager.filter.shape } else { true }
      })
    #expect(
      Self.pieceAuthors(range, 0).allSatisfy { !withoutShapes.covered($0, on: Fix.relayA).contains(Self.older) },
      "without the part's shape, a launch loses its coverage")
  }

  /// The rules a partial range keeps: a refused piece, or a resume that went silent, records nothing for any piece.
  @Test func aRefusalRecordsNothingForAnyPiece() throws {
    var (driver, range) = try Self.fill()
    driver.relayEvents[Fix.relayA] = Self.notes(range, piece: 0, step: 300) + Self.notes(range, piece: 1, step: 300)
    while let id = Self.pending(driver, range, piece: 0) { driver.answer(id) }
    let recorded = driver.recorded.count
    driver.answer(try #require(Self.pending(driver, range, piece: 1)), ends: [.refused("blocked")])
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.recorded.count == recorded)
  }

  @Test func aResumeThatWentSilentRecordsNothingForAnyPiece() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.small)))
    var table: [Int: [RelayURL]] = [:]
    for author in Self.authors {
      table[author] = [Fix.relayA]
      driver.relayEvents[Fix.relayA, default: []] += Fix.notes(author, count: 20, step: 20)
    }
    driver.send(.start(Fix.setup(table)))
    let range = try #require(driver.machine.ranges.values.first)
    #expect(range.pager.pieces.count >= 2)
    driver.answer(try #require(Self.pending(driver, range, piece: 0)))
    driver.answer(try #require(Self.pending(driver, range, piece: 1)), ends: [.timedOut])
    #expect(driver.machine.ranges.isEmpty)
    #expect(driver.recorded.isEmpty)
  }
}
