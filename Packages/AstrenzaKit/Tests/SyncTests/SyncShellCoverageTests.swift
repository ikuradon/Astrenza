import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool
@testable import Store
@testable import Sync
@testable import SyncCore

/// Shell behaviours that each need a test of their own: a discovery fetch with no session, mobile data mode taken by
/// the home sync, the failure count in diagnostics, every chunk of the stored lists, and the sweep cursor kept between
/// slots.
@Suite(.serialized, .hangCap)
struct SyncShellCoverageTests {
  typealias Fix = SyncFixtures

  /// The first index relay's session is refused on the second discovery. Its fetch ends at once without an answer, so
  /// the next step asks for author 0's relay list, finds a newer one there and routes by it.
  @Test func aDiscoveryFetchWithNoSessionLeavesItsAuthorsToTheNextStep() async throws {
    let index = RelayURL("wss://purplepag.es")
    let author = Fix.authors[0]
    let older = Fix.relayList(author, write: [Fix.relayA])
    let newer = author.sign(
      createdAt: Fix.now - 1000, kind: 10_002, tags: [["r", Fix.relayB.string, "write"]], content: "")
    var settings = Fix.settings
    settings.bootstrapRelays = [index.string, Fix.bootA.string]
    let relays = [
      Fix.relay(index, [older]), Fix.relay(Fix.bootA, Fix.accountEvents(follows: [author]) + [older]),
      Fix.relay(Fix.own), Fix.relay(Fix.relayA), Fix.relay(Fix.relayB),
    ]
    let bed = try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.discoveryResult?.routes[author.publicKey]?.relays == [Fix.relayA])
    await bed.deliver(bed.network.publish(newer, on: Fix.bootA))
    // From now on the pool drops every session on the index relay right after it is opened: no session there.
    let sync = bed.sync
    await sync.holdSessionChecks {
      await sync.pool.closeSession(SessionKey(relay: index, account: Fix.account.publicKey))
    }
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.state.discovery.phase == .finished)
    #expect(await bed.state.relays[index]?.sessionRefused == true)
    let result = try #require(await bed.sync.discoveryResult)
    #expect(result.routes[author.publicKey]?.relays == [Fix.relayB], "the newer list from the next step")
  }

  /// On cellular the path arrives while discovery runs, before the home sync starts: the home sync plans with the
  /// mobile data budget from its first plan.
  @Test func theHomeSyncTakesMobileDataModeSetDuringDiscovery() async throws {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.mobileDataBudget = 2
    let bed = try SyncWorld.make(settings: settings)
    await bed.sync.discover()
    await bed.settle()
    await bed.sync.setMobileData(true)
    await bed.sync.startHome()
    await bed.settle()
    let machine = try #require(await bed.sync.machine)
    #expect(machine.mobileData)
    #expect(await bed.state.plan?.relays.count == 2)
    #expect(await bed.sync.pool.sessionLimits.relayBudget == 2)
  }

  /// A sync made with mobile data mode on starts in it: the state, the pool's budget and the first plan.
  @Test func aSyncMadeInMobileDataModeStartsInIt() async throws {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.mobileDataBudget = 2
    settings.mobileDataMode = .on
    let bed = try SyncWorld.make(settings: settings)
    #expect(await bed.state.mobileData)
    #expect(await bed.sync.pool.sessionLimits.relayBudget == 2)
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays.count == 2)
  }

  /// Relay diagnostics shows the connection failures the pool counted for a relay that cannot be reached.
  @Test func diagnosticsShowTheConnectionFailures() async throws {
    let bed = try SyncShellDegradedTests.bed()
    bed.network.setReachable(Fix.relayA, false)
    await bed.discoverAndStart()
    await bed.advance(by: .seconds(4))
    let failures = try #require(await bed.state.relays[Fix.relayA]?.failures)
    #expect(failures >= 2)
    let machine = try #require(await bed.sync.machine)
    #expect(machine.statuses[Fix.relayA]?.failures == failures)
  }

  /// Discovery reads the stored lists of the follows chunk by chunk: every chunk is read, not only the first.
  @Test func theStoredListsOfEveryChunkOfFollowsAreKnown() async throws {
    let store = try GRDBStore()
    let lists = Fix.authors.map { Fix.relayList($0, write: [Fix.relayA]) }
    _ = try store.ingest(Fix.accountEvents(follows: Fix.authors) + lists, from: Fix.bootA)
    let bed = try SyncTestBed(account: Fix.account.publicKey, store: store, knownListChunk: 2)
    let known = await bed.sync.knownLists()
    #expect(Set(known.map(\.id)).isSuperset(of: lists.map(\.id)), "four follows in two chunks of two")
    #expect(known.count == 3 + lists.count)
  }

  /// The store writer keeps the sweep's cursor between slots. Live records come first in key order here, so a sweep
  /// that started over each time would look at them again and again and never reach the orphans after them.
  @Test func theStoreWriterGoesOnWhereTheLastSweepStopped() async throws {
    let store = try GRDBStore()
    let notes = (0..<3).map { Fix.authors[$0].sign(createdAt: Fix.now - 10, kind: 1, content: "live \($0)") }
    _ = try store.ingest(notes, from: Fix.relayA)
    try await store.database.write { db in
      for suffix in ["a", "b", "c"] {
        try db.execute(
          sql: "INSERT INTO event_seen (event_id, relay) VALUES (?, ?)",
          arguments: ["z-orphan-" + suffix, Fix.relayA.string])
      }
    }
    let writer = StoreWriter(store: store)
    await writer.setSweepScanLimit(2)
    var removed = 0
    for _ in 0..<3 {
      if case .success(let count) = await writer.sweep() { removed += count }
    }
    #expect(removed == 3, "three slots of two records reach the three orphans after the three live records")
    let left = try await store.database.read { try String.fetchAll($0, sql: "SELECT event_id FROM event_seen") }
    #expect(Set(left) == Set(notes.map(\.id.hex)))
  }

  /// A relay's diagnostics keep a CLOSED as `closed(…)` and a NOTICE as `notice(…)`, and a refused resume as a range
  /// stalled as refused. The sync probe counts these kinds per relay, never their texts.
  @Test func aRefusingRelayShowsItsClosedAndNoticeKindsAndARefusedResume() async throws {
    let bed = try SyncWorld.make(
      notes: [0: Fix.notes(Fix.authors[0], count: 3)],
      configure: [
        Fix.relayA: {
          $0.refuseAllReason = "error: synthetic refusal"
          $0.unrelatedNoticeEvery = 1
        }
      ])
    await bed.discoverAndStart()
    let relay = try #require(await bed.state.relays[Fix.relayA])
    #expect(relay.notices.contains { $0.hasPrefix("closed(") })
    #expect(relay.notices.contains { $0.hasPrefix("notice(") })
    #expect(relay.resumeResults.contains { if case .incomplete(.stalled(.refused)) = $0 { true } else { false } })
  }
}
