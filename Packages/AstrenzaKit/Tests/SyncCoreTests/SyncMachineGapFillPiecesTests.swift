import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A gap fill pages only the missing pieces of what it asks for (decision 0002, "Gap load"): per relay, the pieces by
/// author set, one planned REQ at a time, under one page count and one time limit; the newer end the whole range newest
/// first, the older end a slice from the oldest end, oldest first. Each rule runs without its mutant and must find
/// nothing wrong, and with its mutant (`GapFillMutant`) and must find what it guards.
struct SyncMachineGapFillPiecesTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests

  /// Three hours ending an hour ago: below the window the start covers.
  static let range = (Fix.now - 3 * 3600)...(Fix.now - 3601)
  static let middle = Fix.now - 2 * 3600

  /// The authors on their relays, open, with the window covered (the start pages nothing) and `covered` besides.
  static func driver(
    _ table: [Int: [RelayURL]], covered: [Absence.Covered] = [], information: RelayInformation = RelayInformation(),
    config: SyncConfig = Fix.config, mutant: GapFillMutant? = nil
  ) -> SyncDriver {
    var driver = SyncDriver(config: config)
    driver.machine.fillMutant = mutant
    driver.autoAnswer = false
    let relays = Set(table.values.flatMap { $0 }).sorted()
    for relay in relays { driver.send(.relayStatus(relay, SyncDriver.status(.open, information: information))) }
    var entries = covered
    for (author, relays) in table.sorted(by: { $0.key < $1.key }) {
      for relay in relays { entries.append(.init(author, relay, (Fix.now - 3600)...Fix.now)) }
    }
    driver.send(.start(Fix.setup(table, coverage: Absence.coverage(entries))))
    return driver
  }

  /// Answers the relay's fetches one by one, oldest request first, calling `check` before each.
  static func answerAll(
    _ driver: inout SyncDriver, on relay: RelayURL, check: (SyncDriver) -> Void = { _ in }
  ) {
    while let id = driver.pending.filter({ $0.value.relay == relay }).keys.min(by: {
      $0.description.count != $1.description.count
        ? $0.description.count < $1.description.count : $0.description < $1.description
    }) {
      check(driver)
      driver.answer(id)
    }
  }

  /// The fetches submitted after the first `count` commands.
  static func fetches(_ driver: SyncDriver, after count: Int) -> [(RelayURL, Filter)] {
    driver.commands[count...].flatMap { command -> [(RelayURL, Filter)] in
      if case .submit(let relay, let spec) = command, spec.mode == .fetch {
        spec.filters.map { (relay, $0) }
      } else {
        []
      }
    }
  }

  static func names(_ filter: Filter, _ author: Int) -> Bool {
    (filter.authors ?? []).contains(Fix.authors[author].publicKey)
  }

  /// `count` notes by the author, one every `step` seconds down from the range's upper end minus 5.
  static func notes(
    _ author: Int, from upper: Int64 = range.upperBound, down lower: Int64 = range.lowerBound, step: Int64
  )
    -> [Event]
  {
    Fix.notes(author, count: Int((upper - lower) / step), newest: upper - 5, step: step)
  }

  // MARK: - The rules and their mutants

  enum Rule: String, CaseIterable, CustomTestStringConvertible {
    case coveredStretchesNotAsked, oneBudgetAcrossPieces, askedAgainAfterAFailedWrite, olderStaysInItsSlice
    case oneRequestPerRelay, streamOnceOnOneSlot, coveredPartsNotAsked, confirmationsNameTheirPage

    var mutant: GapFillMutant {
      switch self {
      case .coveredStretchesNotAsked: .pieceClaimsAllAuthors
      case .oneBudgetAcrossPieces: .pieceBudgetPerPiece
      case .askedAgainAfterAFailedWrite: .fillOverAskedCoverage
      case .olderStaysInItsSlice: .olderAsksAboveSlice
      case .oneRequestPerRelay: .piecesInParallelPerRelay
      case .streamOnceOnOneSlot: .queueBouncesStream
      case .coveredPartsNotAsked: .partsNotRechecked
      case .confirmationsNameTheirPage: .confirmationsNarrowed
      }
    }

    var testDescription: String { rawValue }

    func run(_ mutant: GapFillMutant?) -> [String] {
      switch self {
      case .coveredStretchesNotAsked: SyncMachineGapFillPiecesTests.coveredStretchesNotAsked(mutant)
      case .oneBudgetAcrossPieces: SyncMachineGapFillPiecesTests.oneBudgetAcrossPieces(mutant)
      case .askedAgainAfterAFailedWrite: SyncMachineGapFillPiecesTests.askedAgainAfterAFailedWrite(mutant)
      case .olderStaysInItsSlice: SyncMachineGapFillPiecesTests.olderStaysInItsSlice(mutant)
      case .oneRequestPerRelay: SyncMachineGapFillPiecesTests.oneRequestPerRelay(mutant)
      case .streamOnceOnOneSlot: SyncMachineGapFillPiecesTests.streamOnceOnOneSlot(mutant)
      case .coveredPartsNotAsked: SyncMachineGapFillPartRecheckTests.coveredPartLeavesThePage(mutant)
      case .confirmationsNameTheirPage:
        SyncMachineGapFillConfirmationTests.silentCapProblems(atOldestSecond: false, mutant)
          + SyncMachineGapFillConfirmationTests.silentCapProblems(atOldestSecond: true, mutant)
      }
    }
  }

  @Test(arguments: Rule.allCases) func theFillKeepsItsRule(_ rule: Rule) {
    let problems = rule.run(nil)
    #expect(problems.isEmpty, "\(problems)")
  }

  @Test(arguments: Rule.allCases) func itsMutantBreaksIt(_ rule: Rule) {
    #expect(!rule.run(rule.mutant).isEmpty, "the mutant \(rule.mutant) went unnoticed")
  }

  /// Every mutant guards at least one rule.
  @Test func everyFillMutantIsGuarded() {
    #expect(Set(Rule.allCases.map(\.mutant)) == Set(GapFillMutant.allCases))
  }

  /// Author 1 covered the range's upper part on relay A: no fetch names it there, and the fill stores every post the
  /// relay holds in what was missing.
  static func coveredStretchesNotAsked(_ mutant: GapFillMutant?) -> [String] {
    var driver = Self.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(1, Fix.relayA, Self.middle...Self.range.upperBound)],
      mutant: mutant)
    driver.relayEvents[Fix.relayA] = Self.notes(0, step: 600) + Self.notes(1, step: 600)
    let covered = driver.machine.coverage
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Self.range)))
    Self.answerAll(&driver, on: Fix.relayA)
    var problems: [String] = []
    for (relay, filter) in Self.fetches(driver, after: sent) {
      let asked = (filter.since ?? Self.range.lowerBound)...(filter.until ?? Self.range.upperBound)
      for author in filter.authors ?? []
      where covered.covered(author, on: relay).contains(where: { $0.overlaps(asked) }) {
        problems.append("asked a covered stretch \(asked)")
      }
    }
    let missed = (driver.relayEvents[Fix.relayA] ?? []).filter { event in
      !driver.stored.contains(event.id)
        && !covered.covered(event.pubkey, on: Fix.relayA).contains { $0.contains(event.createdAt) }
    }
    if !missed.isEmpty { problems.append("\(missed.count) missing posts not fetched") }
    return problems
  }

  /// Author 1 covered the upper part: the newest piece names author 0 alone, the next both. Author 0 posts every
  /// minute up there, more than the page count reaches: the cut in the first piece leaves the second unasked, author 1
  /// uncovered there, and the fill cut on relay A.
  static func oneBudgetAcrossPieces(_ mutant: GapFillMutant?) -> [String] {
    var config = Fix.config
    config.gapPages = 3
    var driver = Self.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(1, Fix.relayA, Self.middle...Self.range.upperBound)],
      config: config, mutant: mutant)
    driver.relayEvents[Fix.relayA] =
      Self.notes(0, step: 60) + Self.notes(1, from: Self.middle - 1, step: 600)
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Self.range)))
    let fill = driver.machine.fills
    Self.answerAll(&driver, on: Fix.relayA)
    var problems: [String] = []
    if Self.fetches(driver, after: sent).contains(where: { Self.names($0.1, 1) }) {
      problems.append("the second piece was asked after the cut")
    }
    if driver.machine.gaps(in: Self.range).missing[Fix.authors[1].publicKey] != [
      Self.range.lowerBound...(Self.middle - 1)
    ] {
      problems.append("author 1 covered below the cut")
    }
    if driver.machine.gapStops.ends(of: fill)[Fix.relayA] != .cutByBudget { problems.append("not cut by the budget") }
    if !driver.machine.gapStops.cut(of: fill) { problems.append("the fill does not say it was cut") }
    return problems
  }

  /// The first fill's coverage writes fail: its row stays, and the next tap asks for it again.
  static func askedAgainAfterAFailedWrite(_ mutant: GapFillMutant?) -> [String] {
    var driver = Self.driver([0: [Fix.relayA]], mutant: mutant)
    driver.relayEvents[Fix.relayA] = Self.notes(0, step: 600)
    driver.failsCoverage = { _ in true }
    driver.send(.fillGap(GapFillRequest(Self.range)))
    Self.answerAll(&driver, on: Fix.relayA)
    driver.failsCoverage = { _ in false }
    var problems: [String] = []
    if driver.machine.gaps(in: Self.range).missing[Fix.authors[0].publicKey] != [Self.range] {
      problems.append("the range counts as loaded")
    }
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Self.range)))
    if Self.fetches(driver, after: sent).isEmpty { problems.append("the second tap asked nothing") }
    return problems
  }

  /// An older-end fill of an hour over the three-hour range: nothing above the slice is asked, the piece next to the
  /// slice's oldest end goes first, and the slice's posts are stored, the ones above it not.
  static func olderStaysInItsSlice(_ mutant: GapFillMutant?) -> [String] {
    let slice = Self.range.lowerBound...(Self.range.lowerBound + 3600)
    var driver = Self.driver(
      [0: [Fix.relayA], 1: [Fix.relayA]],
      covered: [.init(1, Fix.relayA, (slice.lowerBound + 1800)...Self.range.upperBound)],
      mutant: mutant)
    driver.relayEvents[Fix.relayA] = Self.notes(0, step: 600) + Self.notes(1, step: 600)
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Self.range, end: .older(span: 3600))))
    let fill = driver.machine.fills
    Self.answerAll(&driver, on: Fix.relayA)
    var problems: [String] = []
    let fetches = Self.fetches(driver, after: sent)
    if fetches.contains(where: { ($0.1.until ?? .max) > slice.upperBound }) { problems.append("asked above the slice") }
    if fetches.first?.1.since != slice.lowerBound || fetches.first.map({ Self.names($0.1, 1) }) != true {
      problems.append("the oldest piece did not go first")
    }
    if driver.machine.gapStops.asked(of: fill) != slice {
      problems.append("asked \(String(describing: driver.machine.gapStops.asked(of: fill)))")
    }
    let events = driver.relayEvents[Fix.relayA] ?? []
    if events.contains(where: {
      slice.contains($0.createdAt) && !driver.stored.contains($0.id) && Self.names(Filter(authors: [$0.pubkey]), 0)
    }) {
      problems.append("a post of the slice not stored")
    }
    if events.contains(where: { $0.createdAt > slice.upperBound && driver.stored.contains($0.id) }) {
      problems.append("a post above the slice stored")
    }
    return problems
  }

  static let many = (0..<300).map { TestSigner(label: "gap-fill-piece-author-\($0)") }

  /// 300 authors on a relay whose messages hold about 200 of them, half of them covered over the upper part: two pieces
  /// by author set, the larger planned into two REQs. Never two REQs of the fill in flight on the relay.
  static func oneRequestPerRelay(_ mutant: GapFillMutant?) -> [String] {
    var driver = SyncDriver()
    driver.machine.fillMutant = mutant
    driver.autoAnswer = false
    driver.send(
      .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxMessageLength: 16_384))))
    var coverage = CoverageSnapshot(kinds: SyncConfig().kinds)
    var routes: [PublicKey: AuthorRoute] = [:]
    for (index, author) in Self.many.enumerated() {
      routes[author.publicKey] = AuthorRoute(author: author.publicKey, relays: [Fix.relayA], source: .relayList)
      let since = index.isMultiple(of: 2) ? Self.middle : Fix.now - 3600
      coverage.record(
        CoverageInterval(
          relay: Fix.relayA, shape: Filter(authors: [author.publicKey], kinds: SyncConfig().kinds).shape, since: since,
          until: Fix.now))
    }
    driver.send(
      .start(SyncSetup(account: Fix.account, follows: Self.many.map(\.publicKey), routes: routes, coverage: coverage)))
    driver.send(.fillGap(GapFillRequest(Self.range)))
    var most = 0
    Self.answerAll(&driver, on: Fix.relayA) { driver in
      most = max(most, driver.pending.values.filter { $0.relay == Fix.relayA }.count)
    }
    var problems: [String] = []
    if most > 1 { problems.append("\(most) REQs of the fill in flight on one relay") }
    if driver.machine.ranges.values.contains(where: { $0.pager.pieces.count < 2 }) || !driver.machine.ranges.isEmpty {
      problems.append("the fill did not end")
    }
    if !Absence.rows(driver).filter({ $0.overlaps(Self.range) }).isEmpty { problems.append("a gap left") }
    return problems
  }

  /// Relay A allows one subscription: its live stream yields to the fill's first piece and goes out again once, after
  /// the third; never between two pieces.
  static func streamOnceOnOneSlot(_ mutant: GapFillMutant?) -> [String] {
    var driver = Self.driver(
      [0: [Fix.relayA], 1: [Fix.relayA], 2: [Fix.relayA]],
      covered: [
        .init(1, Fix.relayA, (Self.range.upperBound - 1800)...Self.range.upperBound),
        .init(2, Fix.relayA, Self.middle...Self.range.upperBound),
      ],
      information: RelayInformation(maxSubscriptions: 1), mutant: mutant)
    guard let live = driver.machine.relays[Fix.relayA]?.live else { return ["no live stream before the fill"] }
    let sent = driver.commands.count
    driver.send(.fillGap(GapFillRequest(Self.range)))
    var pieces: Set<Int> = []
    Self.answerAll(&driver, on: Fix.relayA) { driver in
      pieces.formUnion(driver.machine.ranges.keys)
    }
    var problems: [String] = []
    let after = driver.commands[sent...]
    let cancels = after.filter { $0 == .cancel(Fix.relayA, live) || isLiveCancel($0, driver) }.count
    let submits = after.filter { if case .submit(Fix.relayA, let spec) = $0 { spec.mode == .stream } else { false } }
    if pieces.count != 3 { problems.append("\(pieces.count) pieces, not three") }
    if cancels != 1 { problems.append("\(cancels) stream cancels") }
    if submits.count != 1 { problems.append("\(submits.count) stream submits") }
    if driver.machine.relays[Fix.relayA]?.live == nil { problems.append("no stream after the fill") }
    return problems
  }

  /// A cancel of a live stream of the relay (any of them).
  static func isLiveCancel(_ command: SyncCommand, _ driver: SyncDriver) -> Bool {
    guard case .cancel(Fix.relayA, let id) = command else { return false }
    return id.description.contains("live")
  }
}
