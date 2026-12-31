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

  @Test func diagnosticsSayWhatTheAppFilledByItself() {
    #expect(HomeStatus(SyncState()).filled == nil)
    let noon = Calendar.current.startOfDay(for: now).addingTimeInterval(12 * 3600)
    let unix = Int64(noon.timeIntervalSince1970)
    let time = { (second: Int64, date: Date.FormatStyle.DateStyle) in
      Date(timeIntervalSince1970: TimeInterval(second)).formatted(date: date, time: .shortened)
    }
    let morning = OwnFill(returned: unix, posts: 312, times: (unix - 14_400)...(unix - 600))
    #expect(
      HomeStatus.describe(morning, now: noon)
        == "312 posts, \(time(unix - 14_400, .omitted)) to \(time(unix - 600, .omitted))")
    #expect(
      HomeStatus.describe(morning, now: noon.addingTimeInterval(86_400))
        == "312 posts, \(time(unix - 14_400, .numeric)) to \(time(unix - 600, .numeric))")
    let one = OwnFill(returned: unix, posts: 1, times: unix...unix)
    #expect(HomeStatus.describe(one, now: noon) == "1 post, \(time(unix, .omitted))")
    #expect(HomeStatus.describe(OwnFill(returned: unix), now: noon) == "Nothing was missing")
  }

  @Test func diagnosticsListPlanRelaysUnroutedAuthorsAndSources() {
    let summary = DiagnosticsSummary(homeState)
    #expect(summary.coverage == "110 of 120 follows covered (92%)")
    #expect(summary.relays.map(\.relay) == ["wss://relay.example.com", "wss://relay.example.org"])
    #expect(summary.relays.map(\.link) == ["open", "open"])
    #expect(summary.relays.map(\.authors) == [55, 55])
    #expect(summary.unrouted.map(\.label) == ["outside the budget", "no route", "unreachable for now"])
    #expect(summary.unrouted.map(\.people.count) == [5, 3, 2])
    #expect(summary.routeSources == [.init(label: "kind 10002", count: 100), .init(label: "bootstrap", count: 20)])
  }

  /// Whoever has no relay list is read from bootstrap relays, which say nothing of where they write.
  @Test func thePeopleWithoutARelayComeWithWhatTheirListsName() {
    let people = (1...3).map(FixtureData.key)
    let relays = [RelayURL("wss://relay.example.com"), RelayURL("wss://relay.example.org")]
    var plan = OutboxPlan()
    plan.follows = people
    plan.unrouted = [people[0]: .outsideBudget, people[1]: .outsideBudget, people[2]: .noRoute]
    let routes = [
      people[0]: AuthorRoute(author: people[0], relays: relays, source: .relayList),
      people[1]: AuthorRoute(author: people[1], relays: relays, source: .bootstrap),
    ]
    #expect(
      UnroutedPeople.groups(PlanSummary(plan, routes: routes)) == [
        UnroutedPeople(
          reason: .outsideBudget,
          people: [people[0], people[1]].sorted().map { .init(key: $0, relays: $0 == people[0] ? relays : []) }),
        UnroutedPeople(reason: .noRoute, people: [.init(key: people[2], relays: [])]),
      ])
  }

  /// A relay that fails has its people in the plan until it failed four times, and no marker says that they are missing.
  @Test func whoIsReadFromRelaysThatAllFailIsAmongTheUnreachable() {
    let relay = RelayURL("wss://relay.example.net")
    let person = FixtureData.key(500)
    var state = homeState
    let known = DiagnosticsSummary(state).unrouted.first { $0.reason == .unreachable }?.people ?? []
    state.unanswered = [person: [relay]]
    #expect(DiagnosticsSummary(state).coverage == "109 of 120 follows covered (91%)")
    let unreachable = DiagnosticsSummary(state).unrouted.first { $0.reason == .unreachable }?.people
    #expect(known.count == 2)
    #expect(unreachable == (known + [.init(key: person, relays: [relay])]).sorted { $0.key < $1.key })
  }

  @Test func diagnosticsShowDegradedRelaysUntilTheirCooldownEnds() {
    let summary = DiagnosticsSummary(homeState)
    #expect(
      summary.degraded == [.init(relay: "wss://relay.example.net", until: now.addingTimeInterval(300))])
    #expect(summary.refusing == [.init(relay: "wss://small.example.net", until: now.addingTimeInterval(720))])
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
    #expect(summary.reach == "Read from 2 of 3 relays")
    #expect(summary.leftOut == [.init(relay: "wss://relay.example.net", reason: "cannot serve")])
    // One it should read and does not reach is counted once.
    state.leftOut[RelayURL("wss://relay.example.com")] = .unrouted(.unreachable)
    #expect(DiagnosticsSummary(state).reach == "Read from 1 of 3 relays")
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
