import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// Synthetic home history for the sync scenarios (R12): throwaway authors posting every ten minutes for six hours
/// before the world's epoch (virtual time 0), so a resume at time 0 finds them in its window.
enum SyncPool {
  static let authors = (0..<8).map { TestSigner(label: "sync-world-author-\($0)") }
  static let keys = authors.map(\.publicKey)
  static let relays = [
    "wss://outbox-a.example", "wss://outbox-b.example", "wss://outbox-c.example", "wss://outbox-d.example",
    "wss://outbox-e.example", "wss://outbox-f.example",
  ].map(RelayURL.init)

  /// Notes per author, newest first.
  static let notes: [[Event]] = authors.enumerated().map { index, author in
    (0..<36).map { step in
      author.sign(
        createdAt: World.epoch - 30 - Int64(step * 600 + index * 7), kind: 1,
        content: "sync world note \(index)-\(step)")
    }
  }

  static var config: SyncConfig {
    var config = SyncConfig()
    config.pageLimit = 50
    config.initialWindow = 3600
    return config
  }

  /// A read-only account: no signer, no relay of its own (decision 0002: AUTH cannot complete).
  static let readOnly = AuthContext(isOwnRelay: false, hasSigner: false)

  /// Routes of authors (by index) to relays (by index).
  static func routes(_ table: [Int: [Int]], source: RouteSource = .relayList) -> [PublicKey: AuthorRoute] {
    var routes: [PublicKey: AuthorRoute] = [:]
    for (author, relays) in table {
      routes[keys[author]] = AuthorRoute(author: keys[author], relays: relays.map { Self.relays[$0] }, source: source)
    }
    return routes
  }

  /// Fake relays holding the notes of the authors routed to them (a seeded share of them), read-only sessions.
  static func setups(
    _ table: [Int: [Int]], relayCount: Int, seed: UInt64, configure: (Int, inout FakeRelayConfig) -> Void = { _, _ in }
  ) -> [WorldRelaySetup] {
    var random = SeededRandom(seed: seed &* 31)
    return (0..<relayCount).map { index in
      var config = FakeRelayConfig(url: relays[index])
      config.maxSubscriptions = Int(random.int64(in: 1...10))
      config.sendsHints = random.int64(in: 0...1) == 1
      configure(index, &config)
      let held = table.filter { $0.value.contains(index) }.keys.sorted().flatMap { author in
        notes[author].filter { _ in random.int64(in: 0...99) < 90 }
      }
      return WorldRelaySetup(config: config, events: held, policy: .lazy, auth: readOnly)
    }
  }

  static func setup(_ table: [Int: [Int]], coverage: CoverageSnapshot? = nil) -> SyncSetup {
    SyncSetup(
      account: World.account, follows: table.keys.sorted().map { keys[$0] }, routes: routes(table),
      coverage: coverage ?? CoverageSnapshot(kinds: config.kinds))
  }
}

extension World {
  /// Checks that hold for every sync run (decision 0002); returns the problems found.
  func syncViolations() throws -> [String] {
    let plans = syncRecords.reports.compactMap { report -> OutboxPlan? in
      if case .planned(let plan) = report { plan } else { nil }
    }
    var problems = records.violations + (try coverageViolations()) + planViolations(plans)
    problems += requestViolations(plans)
    for relay in relays where (fakes[relay]?.overLimitREQs ?? 0) > 0 {
      problems.append("\(relay) got REQs over max_subscriptions")
    }
    return problems
  }

  /// Coverage never claims an event the relay holds that the store does not.
  private func coverageViolations() throws -> [String] {
    var problems: [String] = []
    for interval in syncRecords.recorded {
      for event in relayHolds(interval) where try store.event(id: event.id) == nil {
        problems.append("\(interval) claims \(event.id.hex.prefix(8)), not stored")
      }
    }
    return problems
  }

  /// Every plan stays within the budget, and no author is read from more relays than the redundancy, and one that was
  /// learned.
  private func planViolations(_ plans: [OutboxPlan]) -> [String] {
    let config = sync?.config ?? SyncConfig()
    var problems: [String] = []
    for plan in plans {
      if plan.relays.count > config.budget.relays(mobileData: config.mobileData, mode: config.mode) {
        problems.append("plan over budget: \(plan.relays.count)")
      }
      for (author, relays) in plan.relaysByAuthor
      where relays.count > config.budget.redundancy + (plan.learned[author] == nil ? 0 : 1) {
        problems.append("\(author.hex.prefix(8)) read from \(relays.count) relays")
      }
    }
    return problems
  }

  /// Every sync request names only authors some plan assigned to its relay and the home kinds, and every fetch ends.
  private func requestViolations(_ plans: [OutboxPlan]) -> [String] {
    let kinds = sync?.config.kinds ?? SyncConfig().kinds
    var problems: [String] = []
    for (id, relay) in syncRecords.submitted {
      let allowed = Set(plans.flatMap { $0.authorsByRelay[relay] ?? [] })
      for filter in syncRecords.specs[id]?.filters ?? [] {
        if !Set(filter.authors ?? []).isSubset(of: allowed) { problems.append("\(id) asks \(relay) for other authors") }
        if filter.kinds != kinds { problems.append("\(id) kinds \(String(describing: filter.kinds))") }
      }
      if syncRecords.specs[id]?.mode == .fetch, records.outcomes[id] == nil, !syncRecords.cancelled.contains(id) {
        problems.append("\(id) never ended")
      }
    }
    return problems
  }

  var resumeResults: [RelayURL: [ResumeResult]] {
    var results: [RelayURL: [ResumeResult]] = [:]
    for case .resumed(let relay, let result) in syncRecords.reports { results[relay, default: []].append(result) }
    return results
  }

  func stops(_ relay: RelayURL) -> [RangeStop] {
    syncRecords.reports.compactMap { report in
      if case .rangeStopped(relay, _, let stop) = report { stop } else { nil }
    }
  }
}

/// Runs a scenario twice: the same seed must give the same log (decision 0002, harness rules).
func repeatable(seed: UInt64, _ make: () throws -> World) throws -> World {
  let first = try make()
  let second = try make()
  #expect(first.records.logText == second.records.logText, "seed \(seed): the same seed gave another log")
  return first
}

extension World {
  /// The gaps of the home timeline from the coverage the store holds.
  func storedGaps(_ window: ClosedRange<Int64>) throws -> GapReport {
    guard let sync else { return GapReport() }
    return GapReport.compute(
      plan: sync.plan, routes: sync.routes, coverage: try storedCoverage(), window: window,
      unreachable: sync.listedUnreachable)
  }

  /// The window from the sync's start back to its window start.
  var syncWindow: ClosedRange<Int64> { (sync?.windowStart ?? World.epoch)...World.epoch }

  /// Sync requests submitted so far.
  var syncRequestIDs: Set<RequestID> { Set(syncRecords.submitted.keys) }

  /// REQs sent to a relay after a log position.
  func reqs(to relay: RelayURL, after position: Int) -> Int {
    records.log.dropFirst(position).filter { $0.contains(" \(relay.string) > [\"REQ\"") }.count
  }
}
