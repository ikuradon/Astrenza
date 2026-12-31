import Foundation
import RelayPool
import Sync
import SyncCore

/// The Home tab until the timeline comes (M2b-6b): the discovery phase, the plan and the events received.
struct HomeStatus: Equatable {
  var discovery: String
  var plan: String?
  var coverage: String?
  /// Events the relays sent since the sync started (the newest pages and the live streams).
  var newestEvents: Int
  /// What the app last filled by itself.
  var filled: String?
  var paused: String?

  init(_ state: SyncState) {
    discovery = Self.describe(state.discovery)
    if let plan = state.plan {
      self.plan =
        plan.mode == .outbox
        ? String(localized: "\(plan.relays.count) relays, outbox mode")
        : String(localized: "\(plan.relays.count) relays, own relays mode")
      coverage = DiagnosticsSummary.coverage(plan, unanswered: state.unanswered.count)
    }
    newestEvents = state.relays.values.reduce(0) { $0 + $1.events }
    filled = state.ownFill.map { Self.describe($0) }
    paused = Self.describe(paused: state.paused, outage: state.outage)
  }

  /// "312 posts, 7:10 to 14:25"; with the dates once it is not all of today.
  static func describe(_ fill: OwnFill, now: Date = Date()) -> String {
    guard fill.posts > 0, let times = fill.times else { return String(localized: "Nothing was missing") }
    let ends = [times.lowerBound, times.upperBound].map { Date(timeIntervalSince1970: TimeInterval($0)) }
    let isToday = ends.allSatisfy { Calendar.current.isDate($0, inSameDayAs: now) }
    let texts = ends.map { $0.formatted(date: isToday ? .omitted : .numeric, time: .shortened) }
    guard texts[0] != texts[1] else { return String(localized: "\(fill.posts) posts, \(texts[0])") }
    return String(localized: "\(fill.posts) posts, \(texts[0]) to \(texts[1])")
  }

  /// The phase, where the result in use came from, and a discovery running in the background (decision 0002, M2b-L).
  static func describe(_ discovery: DiscoveryState) -> String {
    let isStored = discovery.phase == .finished && discovery.source == .snapshot
    let phase = isStored ? String(localized: "Finished (stored result)") : describe(discovery.phase)
    guard let step = discovery.background else { return phase }
    return String(localized: "\(phase); running again in the background: \(describe(step))")
  }

  static func describe(_ phase: DiscoveryState.Phase) -> String {
    switch phase {
    case .idle: String(localized: "Not started")
    case .finished: String(localized: "Finished")
    case .running(let step): String(localized: "Running: \(describe(step))")
    }
  }

  static func describe(_ step: DiscoveryMachine.Phase) -> String {
    switch step {
    case .idle: String(localized: "starting")
    case .account: String(localized: "the account's lists")
    case .relayLists: String(localized: "relay lists of the follows")
    case .contactLists: String(localized: "contact lists of the follows")
    case .profiles: String(localized: "profiles of the follows")
    case .nip05: String(localized: "NIP-05 addresses of the follows")
    case .done: String(localized: "done")
    }
  }

  static func describe(paused: PauseReason?, outage: Bool) -> String? {
    switch paused {
    case .networkPathDown: return String(localized: "Paused: no network")
    case .background: return String(localized: "Paused: in the background")
    case nil: return outage ? String(localized: "Most relays are failing; this device's network may be down") : nil
    }
  }
}

/// Relay diagnostics: the plan's relays and the share it covers, authors without a usable route by reason, degraded
/// relays until their cooldown ends, where routes came from, notes, and each relay's resume results.
struct DiagnosticsSummary: Equatable {
  struct RelayRow: Equatable, Identifiable {
    var id: String { relay }
    var relay: String
    var authors: Int
    var link: String
    var events: Int
    var failures: Int
  }

  struct Count: Equatable, Identifiable {
    var id: String { label }
    var label: String
    var count: Int
  }

  struct Degraded: Equatable, Identifiable {
    var id: String { relay }
    var relay: String
    var until: Date
  }

  struct LeftOut: Equatable, Identifiable {
    var id: String { relay }
    var relay: String
    var reason: String
  }

  struct Results: Equatable, Identifiable {
    var id: String { relay }
    var relay: String
    var results: [String]
  }

  var coverage: String?
  var relays: [RelayRow] = []
  var unrouted: [UnroutedPeople] = []
  var degraded: [Degraded] = []
  /// The relays that want fewer connections of this device.
  var refusing: [Degraded] = []
  var routeSources: [Count] = []
  var notes: [String] = []
  var resumeResults: [Results] = []
  /// The timeline of a hashtag or a filter: how many of its relays it is read from, and why not from the others.
  var reach: String?
  var leftOut: [LeftOut] = []

  init(_ state: SyncState) {
    if let plan = state.plan {
      coverage = Self.coverage(plan, unanswered: state.unanswered.count)
      relays = plan.relays.map { relay in
        let diagnostics = state.relays[relay] ?? RelayDiagnostics()
        return RelayRow(
          relay: relay.string, authors: diagnostics.authors, link: Self.describe(diagnostics.link),
          events: diagnostics.events, failures: diagnostics.failures)
      }
      unrouted = UnroutedPeople.groups(plan, unanswered: state.unanswered)
      routeSources = plan.routeSources.sorted { $0.key < $1.key }.map {
        Count(label: Self.describe($0.key), count: $0.value)
      }
    }
    degraded = Self.leftAlone(state, until: \.degradedUntil)
    refusing = Self.leftAlone(state, until: \.refusedUntil)
    if let plan = state.plan {
      let relays = Set(plan.relays).union(state.leftOut.keys)
      reach = String(localized: "Read from \(relays.count - state.leftOut.count) of \(relays.count) relays")
    }
    leftOut = state.leftOut.sorted { $0.key < $1.key }.map {
      LeftOut(relay: $0.key.string, reason: Self.describe($0.value))
    }
    leftOut += state.sendsNoNews.sorted().map {
      LeftOut(relay: $0.string, reason: String(localized: "sends no new posts by itself"))
    }
    notes = state.notes.map(Self.describe)
    resumeResults = state.relays.filter { !$0.value.resumeResults.isEmpty }
      .map { Results(relay: $0.key.string, results: $0.value.resumeResults.map(Self.describe)) }
      .sorted { $0.relay < $1.relay }
  }

  private static func leftAlone(_ state: SyncState, until end: (RelayDiagnostics) -> Int64?) -> [Degraded] {
    state.relays.compactMap { relay, diagnostics in
      end(diagnostics).map { Degraded(relay: relay.string, until: Date(timeIntervalSince1970: TimeInterval($0))) }
    }
    .sorted { $0.relay < $1.relay }
  }

  /// `unanswered`: how many the plan covers with relays that are all tried in vain. They stand among the unreachable.
  static func coverage(_ plan: PlanSummary, unanswered: Int) -> String {
    let covered = plan.covered - unanswered
    let share = plan.follows == 0 ? plan.coveredShare : Double(covered) / Double(plan.follows)
    let percent = share.formatted(.percent.precision(.fractionLength(0)))
    return String(localized: "\(covered) of \(plan.follows) follows covered (\(percent))")
  }

  static func describe(_ reason: UnroutedReason) -> String {
    switch reason {
    case .noRoute: String(localized: "no route")
    case .cannotServe: String(localized: "cannot serve")
    case .outsideBudget: String(localized: "outside the budget")
    case .unreachable: String(localized: "unreachable for now")
    }
  }

  /// Event kinds and NIPs have the same name in every language.
  static func describe(_ source: RouteSource) -> String {
    source == .bootstrap ? String(localized: "bootstrap") : source.description
  }

  static func describe(_ reason: LeftOutReason) -> String {
    switch reason {
    case .unrouted(let reason): describe(reason)
    case .notConnected: String(localized: "not connected yet")
    case .waitsForAuth: String(localized: "waits for AUTH")
    case .noSigner: String(localized: "AUTH needs a key or a signer")
    case .authNotAllowed: String(localized: "AUTH not allowed")
    case .noRoom: String(localized: "no subscription left beside Home’s")
    case .notOwn: String(localized: "not one of the relays you read from, and only those are read")
    case .refused(let words) where words.isEmpty: String(localized: "AUTH refused")
    case .refused(let words): String(localized: "AUTH refused: \(words)")
    case .doesNotSearch, .sortsByFit, .searchRefused: describe(search: reason)
    }
  }

  /// How a relay took a search.
  private static func describe(search reason: LeftOutReason) -> String {
    switch reason {
    case .searchRefused(let words) where words.isEmpty: String(localized: "search refused")
    case .searchRefused(let words): String(localized: "search refused: \(words)")
    case .sortsByFit: String(localized: "does not list what it finds newest first")
    default: String(localized: "does not say that it searches")
    }
  }

  static func describe(_ link: RelayStatus.Link?) -> String {
    switch link {
    case nil: String(localized: "no session")
    case .idle: String(localized: "idle")
    case .connecting: String(localized: "connecting")
    case .open: String(localized: "open")
    case .waiting: String(localized: "waiting to retry")
    case .offline: String(localized: "offline")
    case .background: String(localized: "background")
    case .closedForGood: String(localized: "closed")
    }
  }

  static func describe(_ result: ResumeResult) -> String {
    switch result {
    case .complete: String(localized: "complete")
    case .gap(let range): String(localized: "gap of \(range.upperBound - range.lowerBound) s")
    case .incomplete(let stop): String(localized: "incomplete: \(describe(stop))")
    }
  }

  static func describe(_ stop: RangeStop) -> String {
    switch stop {
    case .stalled: String(localized: "stalled")
    case .paused(.networkPathDown): String(localized: "paused, no network")
    case .paused(.background): String(localized: "paused, background")
    case .cannotServe: String(localized: "relay cannot serve")
    case .replanned: String(localized: "replanned")
    case .timeLimit: String(localized: "time limit")
    case .backfillStopped: String(localized: "backfill stopped")
    }
  }

  static func describe(_ note: SyncNote) -> String {
    switch note {
    case .undecodableCoverageShape:
      String(localized: "A stored coverage entry could not be read; its coverage was dropped.")
    case .storeFailed(let relay, let events, _):
      String(localized: "\(events) events from \(relay.string) could not be stored.")
    case .coverageStoreFailed: String(localized: "Coverage could not be written or read.")
    case .retention(let evicted, let shrunk, let swept):
      String(
        localized: """
          Retention removed \(evicted) events, shrank \(shrunk) coverage entries and swept \(swept) relay records.
          """)
    case .retentionFailed: String(localized: "Retention failed.")
    case .snapshotUnusable: String(localized: "The stored discovery result could not be used; discovery ran first.")
    case .snapshotSaveFailed: String(localized: "The discovery result could not be saved for the next launch.")
    case .backgroundDiscoveryCutShort:
      String(localized: "A background discovery could not ask every relay; its result was not used.")
    }
  }
}
