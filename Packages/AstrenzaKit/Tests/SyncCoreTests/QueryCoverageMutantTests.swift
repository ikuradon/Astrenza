import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Every claim the coverage rules forbid, for a query (decision 0005, section 2): each scenario runs the real rules
/// (no mutant) and must find nothing wrong, and runs again with the one broken rule it guards (`CoverageMutant`) and
/// must find the wrong claim. To see a mutant fail by hand, pass it to the scenario's `run(_:)` in
/// `theRulesMakeNoForbiddenClaim`.
struct QueryCoverageMutantTests {
  typealias Fix = SyncFixtures
  typealias Query = QueryFixtures

  /// The scenario that guards each forbidden claim, with the mutant that breaks its rule.
  enum Claim: String, CaseIterable, CustomTestStringConvertible {
    case noEOSE, closed, deadline, unstored, evicted, cutRange, fewerThanLimit, maxLimitBelowRequest
    case maxLimitLearnedLate, search, withdraw, taggedCutPageBudget, taggedCutDeadline, taggedCutPause, lookup

    var mutant: CoverageMutant {
      switch self {
      case .noEOSE: .timedOutPageAnswered
      case .closed: .closedPageAnswered
      case .deadline: .deadlineClaimsWhole
      case .unstored: .unstoredIgnored
      case .evicted: .retentionIgnoresQueries
      case .cutRange: .cutRangeClaimsWhole
      case .fewerThanLimit: .shortPageCompletes
      case .maxLimitBelowRequest, .maxLimitLearnedLate: .pageLimitOverMaxLimit
      case .search: .searchRecorded
      case .withdraw: .withdrawAdds
      case .taggedCutPageBudget, .taggedCutDeadline, .taggedCutPause: .cutRangeDropsTags
      case .lookup: .lookupRecords
      }
    }

    var testDescription: String { rawValue }

    /// How a tagged query's range is cut, for the tagged scenarios.
    var taggedCut: Query.Cut? {
      switch self {
      case .taggedCutPageBudget: .pageBudget
      case .taggedCutDeadline: .deadline
      case .taggedCutPause: .pause
      default: nil
      }
    }

    /// What went wrong in the scenario under `mutant` (nothing, for the real rules).
    func run(_ mutant: CoverageMutant?) -> [String] {
      switch self {
      case .noEOSE, .closed:
        QueryCoverageMutantTests.failingRelay(
          self == .noEOSE ? .timedOut : .closed(RelayReason("error: try later")), mutant)
      case .deadline: QueryCoverageMutantTests.deadline(mutant)
      case .unstored: QueryCoverageMutantTests.unstored(mutant)
      case .evicted: QueryCoverageMutantTests.evicted(mutant)
      case .cutRange: QueryCoverageMutantTests.cutRange(mutant)
      case .fewerThanLimit: QueryCoverageMutantTests.silentCap(mutant)
      case .maxLimitBelowRequest, .maxLimitLearnedLate:
        QueryCoverageMutantTests.saturatedOldestSecond(learnedLate: self == .maxLimitLearnedLate, mutant)
      case .search, .lookup: QueryCoverageMutantTests.recordsNothing(lookup: self == .lookup, mutant)
      case .withdraw: CoverageWithdrawTests.neverAdds(seed: 1, mutant: mutant)
      case .taggedCutPageBudget, .taggedCutDeadline, .taggedCutPause:
        Query.taggedCut(taggedCut ?? .pageBudget, mutant)
      }
    }
  }

  @Test(arguments: Claim.allCases) func theRulesMakeNoForbiddenClaim(_ claim: Claim) {
    #expect(claim.run(nil).isEmpty)
  }

  @Test(arguments: Claim.allCases) func itsMutantMakesOne(_ claim: Claim) {
    #expect(!claim.run(claim.mutant).isEmpty, "the mutant \(claim.mutant) went unnoticed")
  }

  /// Every mutant guards at least one scenario.
  @Test func everyMutantIsGuarded() {
    #expect(Set(Claim.allCases.map(\.mutant)) == Set(CoverageMutant.allCases))
  }

  // MARK: - Scenarios

  static func driver(notes: Int, _ mutant: CoverageMutant?, information: RelayInformation = RelayInformation())
    -> SyncDriver
  {
    var driver = Query.driver(notes: notes, information: information)
    driver.machine.coverageMutant = mutant
    return driver
  }

  /// No EOSE, or CLOSED: the relay answers its first page and then times out, or closes, every page. The relay holds
  /// more, so the range must not complete.
  static func failingRelay(_ end: ChunkEnd, _ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 120, mutant)
    driver.failAfter[Fix.relayA] = (1, end)
    Query.start(&driver)
    return Query.unsound(driver)
  }

  /// The query range runs out of time after one page: it may claim only what that page fetched.
  static func deadline(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 120, mutant)
    driver.autoAnswer = false
    Query.start(&driver)
    guard let id = driver.pending.keys.first, let range = driver.machine.queries.ranges.keys.first else {
      return ["no range paged"]
    }
    driver.answer(id)
    driver.send(.timer(.query(range)))
    return Query.unsound(driver) + (driver.recorded.isEmpty ? ["nothing recorded"] : [])
  }

  /// An event of the first page is not stored: the claim stops above it.
  static func unstored(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 30, mutant)
    driver.unstored = Set([driver.relayEvents[Fix.relayA]?[5].id].compactMap(\.self))
    Query.start(&driver)
    return Query.unsound(driver)
  }

  /// Retention waits while a query range pages: otherwise it could evict events a running range then claims.
  static func evicted(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 30, mutant)
    driver.autoAnswer = false
    Query.start(&driver)
    driver.send(.requestRetention)
    var problems: [String] = []
    if driver.commands.contains(.runRetention), !driver.machine.queries.ranges.isEmpty {
      problems.append("retention ran while a query range paged")
    }
    Query.start(&driver, 2, Query.spec(since: Fix.now - 100))
    if driver.machine.queries.ranges.values.contains(where: { $0.query == QueryID(2) }) {
      problems.append("a query range started while retention waited or ran")
    }
    return problems
  }

  /// Two pages of a longer history: out of pages, the range claims only down to what it fetched.
  static func cutRange(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 200, mutant)
    Query.start(&driver, 1, Query.spec(pages: 2))
    return Query.unsound(driver)
  }

  /// The relay sends at most 20 events per request without saying so: fewer than the limit proves nothing.
  static func silentCap(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 200, mutant)
    driver.caps[Fix.relayA] = 20
    Query.start(&driver, 1, Query.spec(pages: 3))
    return Query.unsound(driver)
  }

  /// The relay's `max_limit` is 20 and its oldest history is one second holding 25 notes: a page planned with the
  /// relay's limit sees that second saturated and leaves it out; a page planned above it reads the cut answer as the
  /// end. `learnedLate`: the limit arrives (its NIP-11 document) after the first page went out.
  static func saturatedOldestSecond(learnedLate: Bool, _ mutant: CoverageMutant?) -> [String] {
    let limited = RelayInformation(maxLimit: 20)
    var driver = Self.driver(notes: 0, mutant, information: learnedLate ? RelayInformation() : limited)
    let second = Fix.now - 500
    driver.relayEvents[Fix.relayA] = (0..<25).map {
      Query.alice.sign(createdAt: second, kind: 1, content: "same second \($0)")
    }
    driver.caps[Fix.relayA] = 20
    driver.autoAnswer = false
    Query.start(&driver)
    if learnedLate { driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: limited))) }
    var answers = 0
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }), answers < 100 {
      driver.answer(id)
      answers += 1
    }
    return Query.unsound(driver)
  }

  /// A search records nothing: no filter carries it, and its other fields would claim all of them.
  static func search(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 30, mutant)
    Query.start(&driver, 1, Query.spec(search: "nostr"))
    return driver.commands.compactMap { command in
      switch command {
      case .recordCompleted(let interval): "a search recorded \(interval)"
      case .recordFilterShape(let relay, let shape): "a search recorded the shape \(shape) on \(relay)"
      default: nil
      }
    }
  }

  /// The queries that record nothing: a search, or a lookup.
  static func recordsNothing(lookup isLookup: Bool, _ mutant: CoverageMutant?) -> [String] {
    if isLookup { return lookup(mutant) }
    return search(mutant)
  }

  /// A lookup of replaceable events (a profile's lists) records nothing, and asks again over a window the relay's
  /// coverage claims for those kinds: a replaceable lookup is not coverage.
  static func lookup(_ mutant: CoverageMutant?) -> [String] {
    var driver = Self.driver(notes: 0, mutant)
    let kinds = [0, 3, 10_002]
    driver.relayEvents[Fix.relayA] = kinds.map { Query.alice.sign(createdAt: Fix.now - 100, kind: $0, content: "") }
    var coverage = ShapeCoverage()
    coverage.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [Query.alice.publicKey], kinds: kinds).shape, since: 0,
        until: Fix.now))
    let spec = QuerySpec(authors: [Query.alice.publicKey], kinds: kinds, pages: 1, recordsCoverage: false)
    Query.start(&driver, 1, spec, coverage: coverage)
    var problems: [String] = driver.commands.compactMap { command in
      switch command {
      case .recordCompleted(let interval): "a lookup recorded \(interval)"
      case .recordFilterShape(let relay, let shape): "a lookup recorded the shape \(shape) on \(relay)"
      default: nil
      }
    }
    if driver.submitted(.fetch).isEmpty { problems.append("a lookup asked nothing over a covered window") }
    if Query.ended(driver) == nil { problems.append("the lookup did not end") }
    return problems
  }
}
