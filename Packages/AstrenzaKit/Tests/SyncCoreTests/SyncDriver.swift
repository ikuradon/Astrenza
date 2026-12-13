import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore

@testable import SyncCore

/// Drives a `SyncMachine` by hand: answers its fetches from fixed events per relay (newest first, `limit` per filter,
/// EOSE), or keeps them pending for a test to answer, and keeps every command (R1: no sessions, no clock).
struct SyncDriver {
  var machine: SyncMachine
  var now = Instant.zero
  var unix: Int64 = SyncFixtures.now
  var commands: [SyncCommand] = []
  var relayEvents: [RelayURL: [Event]] = [:]
  /// Events the "store" fails to write.
  var unstored: Set<EventID> = []
  /// Events the answers delivered and the "store" wrote.
  var stored: Set<EventID> = []
  var autoAnswer = true
  /// Coverage writes that fail: the machine is not told they were recorded.
  var failsCoverage: (CoverageInterval) -> Bool = { _ in false }
  /// Fetches submitted and not answered (when `autoAnswer` is off) or not yet cancelled.
  var pending: [RequestID: (relay: RelayURL, spec: RequestSpec)] = [:]
  var live: [RequestID: (relay: RelayURL, spec: RequestSpec)] = [:]
  /// The most events a relay sends for one filter, whatever the limit asked (its `max_limit`, or a cap it keeps
  /// silent).
  var caps: [RelayURL: Int] = [:]
  /// After this many fetches a relay answered, it answers every fetch with no events and this end.
  var failAfter: [RelayURL: (fetches: Int, end: ChunkEnd)] = [:]
  /// Fetches each relay answered.
  var answered: [RelayURL: Int] = [:]

  init(config: SyncConfig = SyncFixtures.config) {
    machine = SyncMachine(config: config)
  }

  @discardableResult
  mutating func send(_ input: SyncInput) -> [SyncCommand] {
    let produced = machine.handle(input, now: now, unixTime: unix)
    commands += produced
    return carryOut(produced)
  }

  /// Carries out the commands an input produced, and those that carrying them out produced, in order.
  private mutating func carryOut(_ first: [SyncCommand]) -> [SyncCommand] {
    var produced = first
    var index = 0
    while index < produced.count {
      let command = produced[index]
      index += 1
      switch command {
      case .submit(let relay, let spec) where spec.mode == .fetch:
        pending[spec.id] = (relay, spec)
        // The answer carries out what it produces.
        if autoAnswer { answer(spec.id) }
      case .submit(let relay, let spec): live[spec.id] = (relay, spec)
      case .cancel(_, let id):
        pending[id] = nil
        live[id] = nil
      case .recordCompleted(let interval):
        guard !failsCoverage(interval) else { continue }
        let more = machine.handle(.coverageRecorded(interval), now: now, unixTime: unix)
        commands += more
        produced += more
      default: continue
      }
    }
    return produced
  }

  /// Answers a pending fetch from the relay's events.
  @discardableResult
  mutating func answer(_ id: RequestID, ends: [ChunkEnd]? = nil) -> [SyncCommand] {
    guard let (relay, spec) = pending.removeValue(forKey: id) else { return [] }
    var events: [Event] = []
    var ends = ends
    answered[relay, default: 0] += 1
    if let fault = failAfter[relay], answered[relay, default: 0] > fault.fetches, ends == nil {
      ends = spec.filters.map { _ in fault.end }
    } else {
      for filter in spec.filters {
        let matching = (relayEvents[relay] ?? []).filter(filter.matches).sorted(by: Event.listedBefore)
        events += matching.prefix(min(filter.limit ?? .max, caps[relay] ?? .max))
      }
    }
    let failed = events.map(\.id).filter(unstored.contains)
    stored.formUnion(events.map(\.id).filter { !unstored.contains($0) })
    let delivered = machine.handle(.events(relay, id, events, unstored: failed), now: now, unixTime: unix)
    commands += delivered
    var produced = carryOut(delivered)
    let outcome = RequestOutcome(ends: ends ?? spec.filters.map { _ in .eose(hints: nil) })
    produced += send(.finished(relay, id, outcome))
    return produced
  }

  var reports: [SyncReport] {
    commands.compactMap { if case .report(let report) = $0 { report } else { nil } }
  }

  var recorded: [CoverageInterval] {
    commands.compactMap { if case .recordCompleted(let interval) = $0 { interval } else { nil } }
  }

  var cancelled: [RequestID] {
    commands.compactMap { if case .cancel(_, let id) = $0 { id } else { nil } }
  }

  func submitted(_ mode: RequestMode) -> [(RelayURL, RequestSpec)] {
    commands.compactMap { command in
      if case .submit(let relay, let spec) = command, spec.mode == mode { (relay, spec) } else { nil }
    }
  }

  static func status(
    _ link: RelayStatus.Link = .open, authQuestionOpen: Bool = false, information: RelayInformation = RelayInformation()
  ) -> RelayStatus {
    RelayStatus(
      link: link, authQuestionOpen: authQuestionOpen,
      limits: EffectiveLimits(information: information, learned: LearnedLimits()), learned: LearnedLimits())
  }
}

/// Synthetic authors, relays and notes (R12).
enum SyncFixtures {
  static let now: Int64 = 1_700_100_000
  static let account = TestSigner(label: "sync-account").publicKey
  static let authors = (0..<6).map { TestSigner(label: "sync-author-\($0)") }
  static let relayA = RelayURL("wss://sync-a.example")
  static let relayB = RelayURL("wss://sync-b.example")
  static let relayC = RelayURL("wss://sync-c.example")

  static var config: SyncConfig {
    var config = SyncConfig()
    config.pageLimit = 5
    config.initialWindow = 3600
    return config
  }

  static func routes(_ table: [Int: [RelayURL]]) -> [PublicKey: AuthorRoute] {
    var routes: [PublicKey: AuthorRoute] = [:]
    for (index, relays) in table {
      routes[authors[index].publicKey] = AuthorRoute(
        author: authors[index].publicKey, relays: relays, source: .relayList)
    }
    return routes
  }

  static func setup(
    _ table: [Int: [RelayURL]], coverage: CoverageSnapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
  ) -> SyncSetup {
    SyncSetup(
      account: account, follows: table.keys.sorted().map { authors[$0].publicKey }, routes: routes(table),
      coverage: coverage)
  }

  /// `count` notes by the author, one every `step` seconds back from `newest`.
  static func notes(_ author: Int, count: Int, newest: Int64 = now - 10, step: Int64 = 30) -> [Event] {
    (0..<count).map { index in
      authors[author].sign(createdAt: newest - Int64(index) * step, kind: 1, content: "sync note \(author)-\(index)")
    }
  }
}
