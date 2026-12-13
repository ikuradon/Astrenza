import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Shared set-up and the soundness oracle of the query pager tests.
enum QueryFixtures {
  typealias Fix = SyncFixtures
  static let alice = Fix.authors[0]
  static let kinds = SyncConfig().kinds

  /// Alice's relay list naming `relays` as write relays.
  static func lists(_ relays: [RelayURL] = [Fix.relayA]) -> [Event] {
    [alice.sign(createdAt: 1_000, kind: 10_002, tags: relays.map { ["r", $0.string, "write"] }, content: "")]
  }

  static func spec(
    pages: Int = 20, since: Int64 = 0, until: Int64? = nil, search: String? = nil, tags: [String: [String]] = [:]
  ) -> QuerySpec {
    QuerySpec(
      authors: [alice.publicKey], kinds: kinds, tags: tags, search: search, until: until, since: since, pages: pages)
  }

  /// How a tagged query's range is cut short.
  enum Cut: String, CaseIterable, CustomTestStringConvertible {
    case pageBudget, deadline, pause
    var testDescription: String { rawValue }
  }

  /// A query of Alice's notes tagged `t=x`, on a relay that holds as many of her untagged notes in between, cut short
  /// as `cut` says. What went wrong: claims over events not stored, and claims whose shape lost the tag.
  static func taggedCut(_ cut: Cut, _ mutant: CoverageMutant? = nil) -> [String] {
    var driver = driver(notes: 0)
    driver.machine.coverageMutant = mutant
    let tagged = (0..<160).map {
      alice.sign(createdAt: Fix.now - 10 - Int64($0) * 30, kind: 1, tags: [["t", "x"]], content: "tagged \($0)")
    }
    let untagged = (0..<160).map {
      alice.sign(createdAt: Fix.now - 15 - Int64($0) * 30, kind: 1, content: "untagged \($0)")
    }
    driver.relayEvents[Fix.relayA] = tagged + untagged
    let spec = spec(pages: cut == .pageBudget ? 2 : 20, tags: ["t": ["x"]])
    driver.autoAnswer = cut == .pageBudget
    start(&driver, 1, spec)
    if cut != .pageBudget {
      guard let id = driver.pending.keys.first, let range = driver.machine.queries.ranges.keys.first else {
        return ["no range paged"]
      }
      driver.answer(id)
      driver.send(cut == .deadline ? .timer(.query(range)) : .networkPath(available: false))
    }
    var problems = unsound(driver)
    if driver.recorded.isEmpty { problems.append("nothing recorded") }
    problems += driver.recorded.filter { $0.shape.tagValues != ["t": ["x"]] }.map { "\($0) lost the tag" }
    return problems
  }

  /// A driver whose relay A holds `count` notes of Alice, open, no home sync started.
  static func driver(notes count: Int, step: Int64 = 30, information: RelayInformation = RelayInformation())
    -> SyncDriver
  {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: count, step: step)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: information)))
    return driver
  }

  @discardableResult
  static func start(
    _ driver: inout SyncDriver, _ id: Int = 1, _ spec: QuerySpec = spec(), lists: [Event] = lists(),
    coverage: ShapeCoverage = ShapeCoverage()
  ) -> [SyncCommand] {
    driver.send(.query(.start(QueryID(id), spec, lists: lists, coverage: coverage)))
  }

  static func ended(_ driver: SyncDriver, _ id: Int = 1) -> QueryEnd? {
    driver.reports.lazy.compactMap { report -> QueryEnd? in
      if case .queryEnded(let query, let end) = report, query == QueryID(id) { end } else { nil }
    }.first
  }

  /// Claims over an event the relay holds and the store did not write: each one a wrong "covered" claim.
  static func unsound(_ driver: SyncDriver) -> [String] {
    driver.recorded.flatMap { interval -> [String] in
      let filter = interval.shape.filter
      return (driver.relayEvents[interval.relay] ?? []).filter { event in
        filter.matches(event) && (interval.since...interval.until).contains(event.createdAt)
          && !driver.stored.contains(event.id)
      }.map { "\(interval) claims \($0.id) at \($0.createdAt)" }
    }
  }
}

/// The query layer's pagers (decision 0005, section 2): a query pages, on each relay the planner chose, from the top of
/// the newest stretch its coverage lacks down to its floor, and claims only what the coverage rules allow.
struct QueryPagersTests {
  typealias Fix = SyncFixtures
  typealias Query = QueryFixtures

  // MARK: - Paging what coverage lacks

  /// A relay that sent every note completes the query, and the claim covers the whole window.
  @Test func aQueryPagesToCompletionAndClaimsTheWindow() throws {
    var driver = Query.driver(notes: 30)
    Query.start(&driver)
    #expect(Query.ended(driver) == .complete)
    let claim = try #require(driver.recorded.first)
    #expect(claim.relay == Fix.relayA && claim.since == 0 && claim.until == Fix.now)
    #expect(Query.unsound(driver).isEmpty)
    #expect(driver.machine.queries.isEmpty && driver.machine.queries.queries.isEmpty)
  }

  /// Coverage the store holds is not fetched again: a covered window asks nothing and is complete at once.
  @Test func aCoveredWindowAsksNothing() {
    var driver = Query.driver(notes: 30)
    var coverage = ShapeCoverage()
    coverage.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [Query.alice.publicKey], kinds: Query.kinds).shape, since: 0,
        until: Fix.now))
    Query.start(&driver, coverage: coverage)
    #expect(driver.submitted(.fetch).isEmpty)
    #expect(Query.ended(driver) == .complete)
  }

  /// Paging starts below the newest covered stretch and runs down to the query's floor: an older hole under covered
  /// seconds is paged too, and the completed range claims all of it.
  @Test func pagingStartsUnderTheNewestCoverageAndReachesTheFloor() throws {
    var driver = Query.driver(notes: 30)
    var coverage = ShapeCoverage()
    let shape = Filter(authors: [Query.alice.publicKey], kinds: [1, 5, 6, 7]).shape
    coverage.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 300, until: Fix.now))
    coverage.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 2000, until: Fix.now - 900))
    driver.autoAnswer = false
    Query.start(&driver, coverage: coverage)
    let range = try #require(driver.machine.queries.ranges.values.first)
    #expect(range.since == 0 && range.until == Fix.now - 301)
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(Query.ended(driver) == .complete)
    let claim = try #require(driver.recorded.first)
    #expect(claim.since == 0 && claim.until == Fix.now - 301)
    #expect(Query.unsound(driver).isEmpty)
  }

  /// A tagged query cut short (out of pages, out of time, paused) keeps the tag in every claim: the tops its pages
  /// fetched are recorded under the paged filter with only the authors narrowed, never under the authors and kinds
  /// alone, which would claim the untagged notes it never asked for.
  @Test(arguments: Query.Cut.allCases) func aCutTagQueryClaimsOnlyItsTaggedShape(_ cut: Query.Cut) {
    let problems = Query.taggedCut(cut)
    #expect(problems.isEmpty, "\(problems.count) problems, first: \(problems.prefix(2))")
  }

  /// No relay to ask: the query ends partial at once.
  @Test func noRelayEndsPartial() {
    var driver = Query.driver(notes: 3)
    Query.start(&driver, lists: [])
    #expect(Query.ended(driver) == .partial([.noRelay]))
    #expect(driver.recorded.isEmpty)
  }

  /// One of the query's authors has no relay to ask (no list, no home route, no own read relays): the query does not
  /// end complete, since nothing was asked for that author, and only the routed author's range is claimed.
  @Test func anAuthorWithoutARelayLeavesTheQueryPartial() {
    var driver = Query.driver(notes: 30)
    let carol = Fix.authors[2].publicKey
    var spec = Query.spec()
    spec.authors = [Query.alice.publicKey, carol]
    Query.start(&driver, 1, spec)
    #expect(Query.ended(driver) == .partial([.noRelay]))
    #expect(!driver.recorded.isEmpty)
    #expect(driver.recorded.allSatisfy { $0.shape.authors == [Query.alice.publicKey] })
  }

  /// A query runs before the home sync started, and beside it once it runs.
  @Test func aQueryRunsBeforeAndBesideTheHomeSync() {
    var driver = Query.driver(notes: 10)
    Query.start(&driver, 1)
    #expect(Query.ended(driver, 1) == .complete)
    driver.send(.start(Fix.setup([1: [Fix.relayB]])))
    Query.start(&driver, 2, Query.spec(since: Fix.now - 100))
    #expect(Query.ended(driver, 2) == .complete)
  }

  // MARK: - Modes

  /// Mobile data mode: smaller pages, and the query says the mode limited it.
  @Test func mobileDataModeUsesTheSmallerPageAndSaysSo() throws {
    var driver = Query.driver(notes: 60)
    driver.send(.mobileData(true))
    driver.autoAnswer = false
    Query.start(&driver, 1, Query.spec(pages: 1))
    let page = try #require(driver.submitted(.fetch).first?.1.filters.first)
    #expect(page.limit == QueryPlanner.mobileDataPageLimit)
    while let id = driver.pending.keys.first { driver.answer(id) }
    guard case .partial(let reasons) = Query.ended(driver) else {
      Issue.record("not partial")
      return
    }
    #expect(reasons.contains(.mobileData))
  }

  /// "Own relays" mode reads only the own read relays, whatever the author's list says (owner decision 9).
  @Test func ownRelaysModeReadsTheOwnReadRelaysOnly() {
    var config = SyncFixtures.config
    config.mode = .ownRelays
    var driver = SyncDriver(config: config)
    driver.relayEvents[Fix.relayB] = Fix.notes(0, count: 5)
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    var setup = Fix.setup([1: [Fix.relayC]])
    setup.ownReadRelays = [Fix.relayB]
    driver.send(.start(setup))
    Query.start(&driver, lists: Query.lists([Fix.relayA]))
    let asked = Set(driver.submitted(.fetch).filter { $0.1.id.raw.contains("query") }.map(\.0))
    #expect(asked == [Fix.relayB])
    #expect(Query.ended(driver) == .complete)
  }

  // MARK: - Sessions

  /// A one-slot relay: the home stream yields its slot to a query range and goes out again when it ended.
  @Test func aOneSlotStreamYieldsToAQueryRange() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 5)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxSubscriptions: 1))))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    driver.autoAnswer = false
    let before = driver.commands.count
    Query.start(&driver)
    #expect(driver.commands[before...].contains(.cancel(Fix.relayA, live)), "the stream kept the only slot")
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(Query.ended(driver) == .complete)
    #expect(driver.machine.relays[Fix.relayA]?.live != nil, "the stream did not go out again")
  }

  /// A one-slot relay whose stream yielded to a query range turns out unable to serve the account: the range ends and
  /// no stream goes out to the relay that refused, not even one cancelled in the same batch.
  @Test func aRelayThatCannotServeGetsNoStreamAfterTheQueryRange() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 5)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxSubscriptions: 1))))
    #expect(driver.machine.relays[Fix.relayA]?.live != nil)
    driver.autoAnswer = false
    Query.start(&driver)
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream kept the only slot")
    let before = driver.commands.count
    driver.send(.routeCannotServe(Fix.relayA, reason: "paid"))
    let streams = driver.commands[before...].filter { command in
      if case .submit(Fix.relayA, let spec) = command { spec.mode == .stream } else { false }
    }
    #expect(streams.isEmpty, "a stream went out to a relay that cannot serve")
    #expect(Query.ended(driver) == .partial([.stopped(Fix.relayA, .cannotServe)]))
  }

  /// An AUTH question stalls the query's range: nothing is recorded, and the query ends partial.
  @Test func anAuthQuestionStallsAQueryRange() {
    var driver = Query.driver(notes: 30)
    driver.autoAnswer = false
    Query.start(&driver)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    #expect(driver.recorded.isEmpty)
    #expect(Query.ended(driver) == .partial([.stopped(Fix.relayA, .stalled(.auth))]))
  }

  /// The network path going away stops the query's ranges with what they fetched.
  @Test func aLostPathStopsTheQueryWithWhatItFetched() throws {
    var driver = Query.driver(notes: 120)
    driver.autoAnswer = false
    Query.start(&driver)
    driver.answer(try #require(driver.pending.keys.first))
    driver.send(.networkPath(available: false))
    #expect(Query.ended(driver) == .partial([.stopped(Fix.relayA, .paused(.networkPathDown))]))
    let claim = try #require(driver.recorded.first)
    #expect(claim.until == Fix.now && claim.since > 0)
    #expect(Query.unsound(driver).isEmpty)
    Query.start(&driver, 2)
    #expect(Query.ended(driver, 2) == .partial([.paused(.networkPathDown)]))
  }

  /// A cancelled query: its requests are cancelled, nothing is recorded or reported, and retention may run.
  @Test func aCancelledQueryRecordsNothing() throws {
    var driver = Query.driver(notes: 30)
    driver.autoAnswer = false
    Query.start(&driver)
    let request = try #require(driver.pending.keys.first)
    driver.send(.requestRetention)
    driver.send(.query(.cancel(QueryID(1))))
    #expect(driver.cancelled.contains(request))
    #expect(driver.commands.contains(.runRetention))
    #expect(driver.recorded.isEmpty && Query.ended(driver) == nil)
  }

  /// A relay that cannot serve the account ends the query's range there with nothing recorded.
  @Test func aRelayThatCannotServeEndsTheRange() {
    var driver = Query.driver(notes: 30)
    driver.autoAnswer = false
    Query.start(&driver)
    driver.send(.routeCannotServe(Fix.relayA, reason: "paid"))
    #expect(Query.ended(driver) == .partial([.stopped(Fix.relayA, .cannotServe)]))
    #expect(driver.recorded.isEmpty)
  }

  // MARK: - Retention

  /// Retention waits for a query range, and a query started while it waits is held until it finished.
  @Test func retentionWaitsForQueryRangesAndHoldsNewOnes() throws {
    var driver = Query.driver(notes: 30)
    driver.autoAnswer = false
    Query.start(&driver, 1)
    driver.send(.requestRetention)
    #expect(!driver.commands.contains(.runRetention), "retention ran while a query range paged")
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(driver.commands.last == .runRetention)
    let fetches = driver.submitted(.fetch).count
    Query.start(&driver, 2, Query.spec(since: Fix.now - 100))
    #expect(driver.submitted(.fetch).count == fetches, "a query paged while retention ran")
    #expect(Query.ended(driver, 2) == nil)
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.submitted(.fetch).count > fetches, "the held query did not page after retention")
  }

  /// A query held for retention on two relays, the first of which opens an AUTH question meanwhile: when retention
  /// finished the first range stalls at once, and the query must not end while the second is still to start. The
  /// second range is the query's, and cancelling the query cancels it.
  @Test func aHeldQueryDoesNotEndBeforeAllItsRangesStarted() throws {
    var driver = Query.driver(notes: 30)
    driver.relayEvents[Fix.relayB] = driver.relayEvents[Fix.relayA]
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.autoAnswer = false
    driver.send(.requestRetention)
    #expect(driver.commands.contains(.runRetention))
    Query.start(&driver, 1, Query.spec(), lists: Query.lists([Fix.relayA, Fix.relayB]))
    #expect(driver.machine.queries.held.map(\.relay) == [Fix.relayA, Fix.relayB])
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(Query.ended(driver) == nil, "the query ended while a range was still to start")
    let range = try #require(driver.machine.queries.ranges.values.first)
    #expect(range.relay == Fix.relayB && range.query == QueryID(1))
    let request = try #require(range.outstanding.keys.first)
    driver.send(.query(.cancel(QueryID(1))))
    #expect(driver.cancelled.contains(request), "the query's last range could not be cancelled")
    #expect(driver.machine.queries.ranges.isEmpty)
  }

  /// The session of a relay whose query range retention waited for is replaced: the range is held, retention runs,
  /// and the range pages again after it.
  @Test func aReplacedSessionUnderAQueryLetsRetentionRun() throws {
    var driver = Query.driver(notes: 30)
    driver.autoAnswer = false
    Query.start(&driver)
    driver.send(.requestRetention)
    let before = driver.commands.count
    driver.send(.sessionReplaced(Fix.relayA))
    #expect(driver.commands[before...].contains(.runRetention))
    #expect(driver.machine.queries.ranges.isEmpty && driver.machine.queries.held.count == 1)
    driver.send(.retentionFinished(undecodableShapes: [], coverage: driver.machine.coverage))
    #expect(driver.machine.queries.ranges.count == 1)
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(Query.ended(driver) == .complete)
    #expect(Query.unsound(driver).isEmpty)
  }

  // MARK: - Home

  /// A confirmed query claim of a followed author's home shape fills that author's home gap: the home gaps only shrink,
  /// and the floor the run started with (`storedCoverage`) does not move.
  @Test func aConfirmedQueryClaimOnlyShrinksHomeGaps() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 400, step: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let shape = Filter(authors: [Query.alice.publicKey], kinds: Query.kinds).shape
    var stored = CoverageSnapshot(kinds: Query.kinds)
    stored.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 9000, until: Fix.now - 8000))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: stored)))
    let before = driver.machine.homeGaps(unixNow: driver.unix)
    let floor = driver.machine.storedCoverage
    let hole = try #require(before.missing[Query.alice.publicKey]?.first, "no home gap below the window")
    var coverage = ShapeCoverage()
    for range in driver.machine.coverage.covered(Query.alice.publicKey, on: Fix.relayA) {
      coverage.record(
        CoverageInterval(relay: Fix.relayA, shape: shape, since: range.lowerBound, until: range.upperBound))
    }
    Query.start(&driver, 1, Query.spec(since: hole.lowerBound), coverage: coverage)
    #expect(Query.ended(driver) == .complete)
    let after = driver.machine.homeGaps(unixNow: driver.unix)
    #expect(after.missing[Query.alice.publicKey] == nil, "the query did not fill the home gap")
    for (author, ranges) in after.missing {
      let grown = ranges.flatMap { GapReport.subtract(before.missing[author] ?? [], from: $0) }
      #expect(grown.isEmpty, "a home gap grew for \(author)")
    }
    #expect(driver.machine.storedCoverage == floor, "the floor moved")
    #expect(Query.unsound(driver).isEmpty)
  }
}
