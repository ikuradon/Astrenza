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
