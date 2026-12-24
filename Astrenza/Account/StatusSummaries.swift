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
  var paused: String?

  init(_ state: SyncState) {
    discovery = Self.describe(state.discovery)
    if let plan = state.plan {
      let mode = plan.mode == .outbox ? "outbox" : "own relays"
      self.plan = "\(plan.relays.count) relays, \(mode) mode"
      coverage = DiagnosticsSummary.coverage(plan)
    }
    newestEvents = state.relays.values.reduce(0) { $0 + $1.events }
    paused = Self.describe(paused: state.paused, outage: state.outage)
  }

  /// The phase, where the result in use came from, and a discovery running in the background (decision 0002, M2b-L).
  static func describe(_ discovery: DiscoveryState) -> String {
    var text = describe(discovery.phase)
    if discovery.phase == .finished, discovery.source == .snapshot { text += " (stored result)" }
    if let step = discovery.background { text += "; running again in the background: \(describe(step))" }
    return text
  }

  static func describe(_ phase: DiscoveryState.Phase) -> String {
    switch phase {
    case .idle: "Not started"
    case .finished: "Finished"
    case .running(let step): "Running: \(describe(step))"
    }
  }

  static func describe(_ step: DiscoveryMachine.Phase) -> String {
    switch step {
    case .idle: "starting"
    case .account: "the account's lists"
    case .relayLists: "relay lists of the follows"
    case .contactLists: "contact lists of the follows"
    case .profiles: "profiles of the follows"
    case .nip05: "NIP-05 addresses of the follows"
    case .done: "done"
    }
  }

  static func describe(paused: PauseReason?, outage: Bool) -> String? {
    switch paused {
    case .networkPathDown: return "Paused: no network"
    case .background: return "Paused: in the background"
    case nil: return outage ? "Most relays are failing; this device's network may be down" : nil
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
  var unrouted: [Count] = []
  var degraded: [Degraded] = []
  var routeSources: [Count] = []
  var notes: [String] = []
  var resumeResults: [Results] = []
  /// A hashtag's timeline: how many of the account's read relays it is read from, and why not from the others.
  var reach: String?
  var leftOut: [LeftOut] = []

  init(_ state: SyncState) {
    if let plan = state.plan {
      coverage = Self.coverage(plan)
      relays = plan.relays.map { relay in
        let diagnostics = state.relays[relay] ?? RelayDiagnostics()
        return RelayRow(
          relay: relay.string, authors: diagnostics.authors, link: Self.describe(diagnostics.link),
          events: diagnostics.events, failures: diagnostics.failures)
      }
      unrouted = plan.unrouted.map { Count(label: $0.key.description, count: $0.value.count) }
        .sorted { ($0.count, $1.label) > ($1.count, $0.label) }
      routeSources = plan.routeSources.sorted { $0.key < $1.key }.map {
        Count(label: $0.key.description, count: $0.value)
      }
    }
    degraded = state.relays.compactMap { relay, diagnostics in
      diagnostics.degradedUntil.map {
        Degraded(relay: relay.string, until: Date(timeIntervalSince1970: TimeInterval($0)))
      }
    }
    .sorted { $0.relay < $1.relay }
    if let plan = state.plan {
      let relays = Set(plan.relays).union(state.leftOut.keys)
      reach = "Read from \(relays.count - state.leftOut.count) of \(relays.count) read relays"
    }
    leftOut = state.leftOut.sorted { $0.key < $1.key }.map { LeftOut(relay: $0.key.string, reason: $0.value) }
    notes = state.notes.map(Self.describe)
    resumeResults = state.relays.filter { !$0.value.resumeResults.isEmpty }
      .map { Results(relay: $0.key.string, results: $0.value.resumeResults.map(Self.describe)) }
      .sorted { $0.relay < $1.relay }
  }

  static func coverage(_ plan: PlanSummary) -> String {
    let percent = (plan.coveredShare * 100).formatted(.number.precision(.fractionLength(0)))
    return "\(plan.covered) of \(plan.follows) follows covered (\(percent)%)"
  }

  static func describe(_ link: RelayStatus.Link?) -> String {
    switch link {
    case nil: "no session"
    case .idle: "idle"
    case .connecting: "connecting"
    case .open: "open"
    case .waiting: "waiting to retry"
    case .offline: "offline"
    case .background: "background"
    case .closedForGood: "closed"
    }
  }

  static func describe(_ result: ResumeResult) -> String {
    switch result {
    case .complete: "complete"
    case .gap(let range): "gap of \(range.upperBound - range.lowerBound) s"
    case .incomplete(let stop): "incomplete: \(describe(stop))"
    }
  }

  static func describe(_ stop: RangeStop) -> String {
    switch stop {
    case .stalled: "stalled"
    case .paused(.networkPathDown): "paused, no network"
    case .paused(.background): "paused, background"
    case .cannotServe: "relay cannot serve"
    case .replanned: "replanned"
    case .timeLimit: "time limit"
    case .backfillStopped: "backfill stopped"
    }
  }

  static func describe(_ note: SyncNote) -> String {
    switch note {
    case .undecodableCoverageShape: "A stored coverage entry could not be read; its coverage was dropped."
    case .storeFailed(let relay, let events, _): "\(events) events from \(relay.string) could not be stored."
    case .coverageStoreFailed: "Coverage could not be written or read."
    case .retention(let evicted, let shrunk, let swept):
      "Retention removed \(evicted) events, shrank \(shrunk) coverage entries and swept \(swept) relay records."
    case .retentionFailed: "Retention failed."
    case .snapshotUnusable: "The stored discovery result could not be used; discovery ran first."
    case .snapshotSaveFailed: "The discovery result could not be saved for the next launch."
    case .backgroundDiscoveryCutShort: "A background discovery could not ask every relay; its result was not used."
    }
  }
}
