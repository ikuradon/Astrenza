import Foundation
import NostrKit
import RelayCore
import Store
import Sync
import SyncCore

// The local live sync probe (decision 0002, R10: local tier only, never in CI). It runs the `Sync` shell for one
// read-only account taken from the environment (`PROBE_ACCOUNT`: an npub, nprofile or NIP-05 address), on the
// bootstrap relays without purplepag.es and an in-memory store: discovery, then the home sync until every planned relay
// reported its resume, or the time limit. Read-only: no key, no AUTH, no write to any relay, no file written.
//
// It prints aggregates only: route sources, plan size, covered share, events per relay (bootstrap relays by name,
// other relays numbered) with its resume result kinds and how many CLOSED and NOTICE messages it sent, gaps and
// timings. Never the account, its name, follows, any event content or the text of a CLOSED or NOTICE.
//
//   PROBE_ACCOUNT=<npub or name@domain> swift run sync-probe

let homeTimeLimit: Duration = .seconds(90)
let discoveryTimeLimit: Duration = .seconds(60)

func fail(_ message: String) -> Never {
  print("sync-probe: \(message)")
  exit(1)
}

guard let entry = ProcessInfo.processInfo.environment["PROBE_ACCOUNT"], !entry.isEmpty else {
  fail("set PROBE_ACCOUNT to an npub, nprofile or NIP-05 address")
}

let clock = ContinuousClock()
let started = clock.now
let resolver = URLSessionNIP05Resolver(userAgent: "Astrenza/0.1")
let account: PublicKey
do {
  account = try await AccountEntry.resolve(entry, nip05: resolver).0
} catch {
  // Only the case name: never the entry or the lookup's text.
  let reason: String
  switch error {
  case .unrecognised: reason = "unrecognised"
  case .lookup(let lookup): reason = "lookup " + String(describing: lookup).prefix { $0 != "(" }
  }
  fail("the account entry did not resolve (\(reason))")
}
let resolved = clock.now

var settings = SyncSettings()
settings.bootstrapRelays = BootstrapRelays.defaults.map(\.string).filter { !$0.contains("purplepag.es") }
let bootstrap = Set(settings.bootstrap)
let store: GRDBStore
do {
  store = try GRDBStore()
} catch {
  fail("the in-memory store did not open (\(error))")
}
let sync = Sync(account: account, settings: settings, environment: .live(store: store))

/// Waits for a state that meets the condition, or the time limit; returns the last state seen.
func waitForState(limit: Duration, until condition: @escaping @Sendable (SyncState) -> Bool) async -> SyncState {
  await withTaskGroup(of: SyncState?.self) { group in
    group.addTask {
      var last = SyncState()
      for await state in await sync.states() {
        last = state
        if condition(state) { return state }
      }
      return last
    }
    group.addTask {
      try? await Task.sleep(for: limit)
      return nil
    }
    let first = await group.next().flatMap(\.self)
    group.cancelAll()
    if let first { return first }
    return await sync.state
  }
}

await sync.discover()
let discovered = await waitForState(limit: discoveryTimeLimit) { $0.discovery.phase == .finished }
let discoveryEnded = clock.now
guard discovered.discovery.phase == .finished, let summary = discovered.discovery.account else {
  await sync.stop()
  fail("discovery did not finish within \(discoveryTimeLimit)")
}

/// A planned relay reported its resume, or cannot serve, or got no session.
@Sendable func settled(_ state: SyncState) -> Bool {
  guard let plan = state.plan else { return false }
  return plan.relays.allSatisfy { relay in
    guard let diagnostics = state.relays[relay], diagnostics.authors > 0 else { return true }
    return !diagnostics.resumeResults.isEmpty || diagnostics.cannotServe != nil || diagnostics.sessionRefused
  }
}

await sync.startHome()
let home = await waitForState(limit: homeTimeLimit, until: settled)
let homeEnded = clock.now
await sync.stop()

// MARK: - Aggregates

func milliseconds(_ duration: Duration) -> Int {
  Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
}

/// The kinds of a relay's resume results; `refused` is a range the relay closed or refused, apart from the other
/// incomplete ones.
struct ResumeKinds {
  var complete = 0
  var gap = 0
  var incomplete = 0
  var refused = 0

  mutating func add(_ result: ResumeResult) {
    switch result {
    case .complete: complete += 1
    case .gap: gap += 1
    case .incomplete(.stalled(.refused)): refused += 1
    case .incomplete: incomplete += 1
    }
  }

  mutating func add(_ other: ResumeKinds) {
    complete += other.complete
    gap += other.gap
    incomplete += other.incomplete
    refused += other.refused
  }

  var text: String { "complete=\(complete) gap=\(gap) incomplete=\(incomplete) refused=\(refused)" }
}

/// CLOSED and NOTICE messages among the relay's kept diagnostics, counted by their kind only. The list keeps the
/// newest `RelayDiagnostics.listLimit`; a full list is marked, as its counts may be short.
func messageCounts(_ notices: [String]) -> String {
  let closed = notices.filter { $0.hasPrefix("closed(") }.count
  let notice = notices.filter { $0.hasPrefix("notice(") || $0.hasPrefix("requestRefusedByNotice(") }.count
  let full = notices.count >= RelayDiagnostics.listLimit ? " (list full)" : ""
  return "closed=\(closed) notice=\(notice)\(full)"
}

func sources(_ counts: [RouteSource: Int]) -> String {
  counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
}

print("sync-probe (aggregates only)")
print("follows: \(summary.followCount); own read relays: \(summary.ownReadRelays.count)")
print("route sources (discovery): \(sources(summary.routeSources))")
guard let plan = home.plan else { fail("no plan") }
print(
  "plan: \(plan.relays.count) relays, mode \(plan.mode), most \(settings.syncConfig.budget.relays(mobileData: settings.mobileData, mode: plan.mode))"
)
print(
  "covered: \(plan.covered)/\(plan.follows) (\(String(format: "%.1f", plan.coveredShare * 100))%)"
)
print("route sources (planned follows): \(sources(plan.routeSources))")
let unrouted = plan.unrouted.map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: " ")
print("unrouted: \(unrouted.isEmpty ? "none" : unrouted)")

let relays = home.relays.filter { $0.value.role != nil || $0.value.events > 0 }
var others = 0
var resumed = ResumeKinds()
print("events per relay (role, authors, events, unstored, resume results, CLOSED and NOTICE messages):")
for (relay, diagnostics) in relays.sorted(by: { ($0.value.events, $1.key) > ($1.value.events, $0.key) }) {
  let name: String
  if bootstrap.contains(relay) {
    name = relay.string
  } else {
    others += 1
    name = "relay #\(others)"
  }
  var kinds = ResumeKinds()
  for result in diagnostics.resumeResults { kinds.add(result) }
  resumed.add(kinds)
  let role = diagnostics.role.map { "\($0)" } ?? "-"
  let flags = [
    diagnostics.cannotServe != nil ? "cannot serve" : nil, diagnostics.sessionRefused ? "session refused" : nil,
  ].compactMap(\.self)
  print(
    "  \(name): \(role), \(diagnostics.authors), \(diagnostics.events), \(diagnostics.unstored), "
      + "\(diagnostics.resumeResults.count) (\(kinds.text)), \(messageCounts(diagnostics.notices))"
      + "\(flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]")")
}
print("resume group results: \(resumed.text)")
let gapSeconds = home.gaps.reduce(Int64(0)) { $0 + $1.upperBound - $1.lowerBound }
print("gaps: \(home.gaps.count) ranges, \(gapSeconds) s; authors with gaps: \(home.authorsWithGaps)")
print("notes: \(home.notes.count); outage: \(home.outage)")
print(
  "timing: entry \(milliseconds(resolved - started)) ms, discovery \(milliseconds(discoveryEnded - resolved)) ms, "
    + "home \(milliseconds(homeEnded - discoveryEnded)) ms\(settled(home) ? "" : " (time limit reached)")")
