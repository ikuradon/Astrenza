import AstrenzaCore
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import Testing

@testable import RelayPool
@testable import Sync

/// Learned relay limits kept in the store (decision 0002: learned limits persist per relay).
@Suite(.serialized, .timeLimit(.minutes(2)))
struct StoredLearnedLimitsTests {
  typealias Fix = SyncFixtures

  @Test func everyKindOfLimitSurvivesARoundTrip() async throws {
    let store = try GRDBStore()
    let limits = StoredLearnedLimits(store: store)
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: [1, 6]).shape
    let saved = PersistedLearnedLimits(
      concurrencyCap: 3, rateLevel: ["REQ": 2], refusedShapes: [shape: 4], classes: [.searchOnly],
      learnedAtUnixMilliseconds: [
        .concurrencyCap: 1_700_000_000_000, .shape(shape): 1_700_000_001_000,
        .relayClass(.searchOnly): 1_700_000_002_000,
      ])
    await limits.save(saved, relay: Fix.relayA)
    #expect(await limits.load(relay: Fix.relayA) == saved)
    #expect(await limits.load(relay: Fix.relayB) == nil)
  }

  /// A relay rate-limits the first sync; a later `Sync` on the same store starts with what was learned.
  @Test func limitsLearnedByOneSyncReachTheNext() async throws {
    let notes = Fix.notes(Fix.authors[0], count: 3)
    let first = try SyncWorld.make(notes: [0: notes], configure: [Fix.relayA: { $0.rateLimitEvery = 1 }])
    await first.discoverAndStart()
    await first.sync.stop()
    let stored = await StoredLearnedLimits(store: first.store).load(relay: Fix.relayA)
    let level = try #require(stored?.rateLevel["REQ"])
    #expect(level >= 1)
    let second = try SyncTestBed(
      account: Fix.account.publicKey, settings: Fix.settings, relays: [Fix.relay(Fix.relayA, notes)],
      store: first.store)
    let key = SessionKey(relay: Fix.relayA, account: Fix.account.publicKey)
    let session = await second.sync.pool.openSession(relay: Fix.relayA, account: Fix.account.publicKey, role: .outbox)
    #expect(session == key)
    await second.settle()
    #expect(await second.sync.pool.slots[key]?.session.requests.learned.rateLevel["REQ"] == level)
  }
}
