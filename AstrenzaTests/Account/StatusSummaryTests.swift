import Foundation
import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza

struct StatusSummaryTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  var homeState: SyncState {
    var state = SyncState()
    state.discovery.phase = .finished
    FixtureData.home(&state, now: now)
    return state
  }

  @Test func homeShowsDiscoveryPlanAndTheEventsReceived() {
    var state = SyncState()
    #expect(HomeStatus(state).discovery == "Not started")
    #expect(HomeStatus(state).plan == nil)
    state.discovery.phase = .running(.relayLists)
    #expect(HomeStatus(state).discovery == "Running: relay lists of the follows")
    let home = HomeStatus(homeState)
    #expect(home.discovery == "Finished")
    #expect(home.plan == "2 relays, outbox mode")
    #expect(home.coverage == "110 of 120 follows covered (92%)")
    #expect(home.newestEvents == 140 + 170)
    #expect(home.paused == nil)
  }

  /// The diagnostics say when the result in use is the stored one and when discovery runs again behind it; Home's
  /// layout does not change for either.
  @Test func diagnosticsShowTheStoredResultAndTheBackgroundDiscovery() {
    var state = homeState
    state.discovery.source = .snapshot
    state.discovery.background = .relayLists
    #expect(
      HomeStatus(state).discovery
        == "Finished (stored result); running again in the background: relay lists of the follows")
    state.discovery.background = nil
    state.discovery.source = .discovery
    #expect(HomeStatus(state).discovery == "Finished")
    #expect(!HomeView.showsLoadingCard(state))
  }

  @Test func homeSaysWhySyncIsPaused() {
    #expect(HomeStatus.describe(paused: .networkPathDown, outage: false) == "Paused: no network")
    #expect(HomeStatus.describe(paused: .background, outage: true) == "Paused: in the background")
    #expect(HomeStatus.describe(paused: nil, outage: true) != nil)
    #expect(HomeStatus.describe(paused: nil, outage: false) == nil)
  }

  @Test func diagnosticsListPlanRelaysUnroutedAuthorsAndSources() {
    let summary = DiagnosticsSummary(homeState)
    #expect(summary.coverage == "110 of 120 follows covered (92%)")
    #expect(summary.relays.map(\.relay) == ["wss://relay.example.com", "wss://relay.example.org"])
    #expect(summary.relays.map(\.link) == ["open", "open"])
    #expect(summary.relays.map(\.authors) == [55, 55])
    #expect(
      summary.unrouted == [
        .init(label: "outside the budget", count: 5), .init(label: "no route", count: 3),
        .init(label: "unreachable for now", count: 2),
      ])
    #expect(summary.routeSources == [.init(label: "kind 10002", count: 100), .init(label: "bootstrap", count: 20)])
  }

  @Test func diagnosticsShowDegradedRelaysUntilTheirCooldownEnds() {
    let summary = DiagnosticsSummary(homeState)
    #expect(
      summary.degraded == [.init(relay: "wss://relay.example.net", until: now.addingTimeInterval(300))])
  }

  @Test func diagnosticsShowResumeResultsPerRelayAndNotes() {
    let summary = DiagnosticsSummary(homeState)
    #expect(summary.resumeResults.map(\.relay) == ["wss://relay.example.com", "wss://relay.example.org"])
    #expect(summary.resumeResults.first?.results == ["complete", "gap of 3,600 s"])
    #expect(summary.notes.count == 1)
    #expect(DiagnosticsSummary.describe(.incomplete(.paused(.background))) == "incomplete: paused, background")
  }

  @Test func diagnosticsNameTheRelaysAHashtagIsNotReadFrom() {
    var state = homeState
    state.leftOut = [RelayURL("wss://relay.example.net"): .unrouted(.cannotServe)]
    let summary = DiagnosticsSummary(state)
    #expect(summary.reach == "Read from 2 of 3 read relays")
    #expect(summary.leftOut == [.init(relay: "wss://relay.example.net", reason: "cannot serve")])
    // One it should read and does not reach is counted once.
    state.leftOut[RelayURL("wss://relay.example.com")] = .unrouted(.unreachable)
    #expect(DiagnosticsSummary(state).reach == "Read from 1 of 3 read relays")
    #expect(DiagnosticsSummary.describe(.noSigner) == "AUTH needs a key or a signer")
    #expect(
      DiagnosticsSummary.describe(.refused("restricted: members only")) == "AUTH refused: restricted: members only")
  }

  @Test func withoutAPlanDiagnosticsAreEmpty() {
    let summary = DiagnosticsSummary(SyncState())
    #expect(summary.coverage == nil)
    #expect(summary.relays.isEmpty)
    #expect(summary.unrouted.isEmpty)
    #expect(summary.degraded.isEmpty)
  }
}
