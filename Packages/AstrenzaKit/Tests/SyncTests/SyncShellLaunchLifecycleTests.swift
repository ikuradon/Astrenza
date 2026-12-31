import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The background discovery of a launch from the stored snapshot (decision 0002, "Launch from the stored discovery
/// snapshot"): `stop()` during it or during a swap, the socket cap it shares with the home sync, pull to refresh's
/// 15-minute rule, and the background.
@Suite(.serialized, .hangCap)
struct SyncShellLaunchLifecycleTests {
  typealias Fix = SyncFixtures
  typealias Launch = SyncShellLaunchTests

  /// The sync machine exists before the home sync starts and takes the app's inputs, but the background discovery of a
  /// launch waits for the start: a network path that comes first opens no socket.
  @Test func theBackgroundDiscoveryWaitsForTheHomeSyncsStart() async throws {
    let (store, _) = try await Launch.firstRun()
    let bed = try SyncWorld.make(store: store)
    await bed.sync.launch()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.settle()
    #expect(await bed.sync.discoveryRunning == false, "discovery ran before the home sync started")
    #expect(bed.transport.actions.isEmpty, "a socket opened before the home sync started")
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.homeRuns)
    #expect(await bed.state.discovery.background == nil, "the background discovery did not finish")
    #expect(await bed.sync.lastDiscoveryFinish != nil, "the background discovery did not run after the start")
  }

  /// `stop()` while the background discovery runs: no session stays open, and nothing is handled after it.
  @Test func aStopDuringTheBackgroundDiscoveryEndsEverything() async throws {
    let (store, _) = try await Launch.firstRun()
    let bed = try await Launch.launched(store, configure: Launch.boots)
    #expect(await bed.state.discovery.background != nil)
    let saved = try Launch.snapshot(store)
    await bed.sync.stop()
    await bed.advance(by: .seconds(120))
    #expect(await bed.sync.sessions.isEmpty)
    #expect(await bed.state.discovery.changes == 0)
    #expect(try Launch.snapshot(store) == saved, "a stopped sync saved a snapshot")
  }

  /// `stop()` while a swap opens the new relays: the session it was opening is closed again and nothing else opens; a
  /// sync started after it on the same store launches from the snapshot the swap saved.
  @Test func aStopDuringASwapLeavesNoSessionAndTheNextLaunchUsesTheNewSnapshot() async throws {
    let (store, _) = try await Launch.firstRun()
    let newer = Fix.authors[0].sign(
      createdAt: Fix.now - 100, kind: 10_002, tags: [["r", "wss://relay-d.example.com", "write"]], content: "")
    let bed = try SyncWorld.make(store: store)
    bed.network.add(Fix.relay(RelayURL("wss://relay-d.example.com")))
    bed.network.store([newer], on: Fix.bootA)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.state.discovery.changes == 1)
    #expect(
      try Launch.snapshot(store).result.routes[Fix.authors[0].publicKey]?.relays == [
        RelayURL("wss://relay-d.example.com")
      ])
    await bed.sync.stop()
    #expect(await bed.sync.sessions.isEmpty)

    let next = try await Launch.launched(store, configure: Launch.boots)
    #expect(await next.state.discovery.source == .snapshot)
    #expect(await next.sync.machine?.plan.relays.contains(RelayURL("wss://relay-d.example.com")) == true)
  }

  /// The swap's session open is held while `stop()` comes: the open is undone and no other session opens.
  @Test func aStopWhileTheSwapOpensARelayClosesIt() async throws {
    let (store, _) = try await Launch.firstRun()
    let relayD = RelayURL("wss://relay-d.example.com")
    let newer = Fix.authors[0].sign(
      createdAt: Fix.now - 100, kind: 10_002, tags: [["r", relayD.string, "write"]], content: "")
    let bed = try SyncWorld.make(store: store)
    bed.network.add(Fix.relay(relayD))
    bed.network.store([newer], on: Fix.bootA)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.sync.drain()
    // Every session of the plan and of discovery is open; the next open is the swap's relay D, held after the open.
    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    let settling = Task { await bed.settle() }
    _ = await spin(until: { await gate.holding == 1 })
    #expect(await bed.sync.state.discovery.changes == 1, "the held open is not the swap's")
    let stopping = Task { await bed.sync.stop() }
    _ = await spin(until: { await bed.sync.stopped })
    await gate.release()
    await stopping.value
    await settling.value
    #expect(await bed.sync.sessions.isEmpty)
    #expect(await bed.sync.pool.hasSession(SessionKey(relay: relayD, account: Fix.account.publicKey)) == false)
  }

  /// A socket cap one above the home plan: discovery shares the plan's sessions and takes the one free socket for the
  /// rest, one relay at a time, and still finishes; the home plan's relays all get their sessions.
  @Test func theHomePlanAndTheBackgroundDiscoveryShareTheSocketCap() async throws {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.outboxBudget = 4
    settings.mobileDataBudget = 4
    settings.socketCap = 5
    let first = try SyncWorld.make(settings: settings)
    await first.discoverAndStart()
    await first.sync.stop()
    let bed = try SyncWorld.make(settings: settings, store: first.store)
    await bed.sync.launch()
    await bed.sync.startHome()
    var most = 0
    for _ in 0..<200 {
      await bed.sync.drain()
      most = max(most, await bed.sync.sessions.count)
      let deliveries = bed.network.handleNewActions(bed.transport.actions)
      if deliveries.isEmpty, bed.network.state.withLock({ $0.handled }) == bed.transport.actions.count { break }
      await bed.deliver(deliveries)
    }
    await bed.settle()
    let state = await bed.state
    #expect(most <= 5, "\(most) sessions under a cap of 5")
    #expect(state.discovery.background == nil, "the background discovery did not finish")
    #expect(!state.notes.contains(.backgroundDiscoveryCutShort))
    let plan = try #require(await bed.sync.machine?.plan.relays)
    #expect(plan.allSatisfy { state.relays[$0]?.sessionRefused != true }, "a planned relay was refused a session")
    #expect(Launch.discoveryRequests(bed) > 0)
  }

  /// Pull to refresh starts a background discovery only when the last one finished more than 15 minutes ago, and does
  /// not wait for it. One follow on relays A and B: the bootstrap relays serve discovery only.
  @Test func pullToRefreshRediscoversAfterFifteenMinutes() async throws {
    let first = try SyncWorld.twoRelays(budget: 3)
    await first.discoverAndStart()
    await first.sync.stop()
    let bed = try SyncWorld.twoRelays(budget: 3, store: first.store)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.state.discovery.background == nil)
    await bed.advance(by: .seconds(15 * 60 - 1))
    let before = Launch.discoveryRequests(bed)
    try await Self.pull(bed)
    #expect(Launch.discoveryRequests(bed) == before, "a discovery ran within 15 minutes")
    await bed.advance(by: .seconds(2))
    // The bootstrap relays stop answering: the refresh returns while the discovery it started still runs.
    for boot in [Fix.bootA, Fix.bootB] {
      bed.network.state.withLock { $0.relays[boot]?.config.neverAnswer = true }
    }
    try await Self.pull(bed)
    #expect(await bed.sync.discoveryRunning, "the refresh waited for the discovery it started")
    #expect(Launch.discoveryRequests(bed) > before, "no discovery after 15 minutes")
    await bed.sync.stop()
  }

  /// A pull to refresh: the resume it starts is answered, and it returns.
  static func pull(_ bed: SyncTestBed) async throws {
    let refresh = Task { await bed.sync.refresh() }
    _ = await spin(until: { await bed.state.resuming })
    await bed.settle()
    _ = await refresh.value
  }

  /// The background ends a background discovery (its answers would be missing, not unchanged); back in the foreground it
  /// runs again and finishes.
  @Test func theBackgroundInterruptsTheBackgroundDiscovery() async throws {
    let (store, _) = try await Launch.firstRun()
    let bed = try await Launch.launched(store, configure: Launch.boots)
    #expect(await bed.state.discovery.background != nil)
    await bed.sync.setForeground(false)
    await bed.settle()
    #expect(await bed.state.discovery.background == nil)
    #expect(await bed.sync.discoveryRunning == false)
    #expect(await bed.state.discovery.changes == 0)
    let before = Launch.discoveryRequests(bed)
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(await bed.sync.discoveryRunning, "the discovery did not run again in the foreground")
    #expect(Launch.discoveryRequests(bed) > before)
  }
}
