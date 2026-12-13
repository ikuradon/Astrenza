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

/// A query stream without its local read, and the coverage a query reads back (decision 0002, "Query layer"): what a
/// profile list shows down to.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellQueryCoverageTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  /// `readsLocal` false: no `.local`, though the store holds a match; the fetched batches and the end still come.
  @Test func aStreamThatReadsNothingLocalSendsNoLocalResult() async throws {
    let bed = try await World.discovered()
    let early = Fix.authors[0].sign(createdAt: Fix.now - 2 * World.hour, kind: 1, content: "stored before")
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: early))], from: Fix.relayA)
    let reader = QueryReader(await bed.sync.query(World.spec(), readsLocal: false))
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(!reader.updates.contains { if case .local = $0 { true } else { false } }, "\(reader.updates)")
    let fetched = Set(Fix.notes(Fix.authors[0], count: 3).map(\.id))
    #expect(Set(reader.storedBeforeEnd.map(\.id)) == fetched, "every fetched note before the end")
  }

  /// Nothing is covered before the query; after it completed its window is, read from the store, and after a relaunch
  /// on the same store the same, before any query runs.
  @Test func theCoverageIsWhatAQueryClaimedAndOutlivesARelaunch() async throws {
    let first = try await World.discovered()
    let spec = World.spec()
    #expect(await first.sync.queryCoverage(spec) == [])
    let reader = await World.read(spec, in: first)
    #expect(await World.ended(reader, in: first) == .complete)
    let covered = await first.sync.queryCoverage(spec)
    #expect(covered.count == 1 && covered.first?.lowerBound == spec.since, "\(covered)")
    #expect((covered.first?.upperBound ?? 0) >= Fix.now, "\(covered)")
    await first.sync.stop()

    let second = try SyncWorld.make(store: first.store)
    #expect(await second.sync.queryCoverage(spec) == covered)
  }

  /// Only the relays the planner picks for the author count (author 0 writes to relay A), in any recorded shape that
  /// implies the query (the home sync's, with more authors and kinds, too), clipped to the query's window.
  @Test func onlyThePlannedRelaysClaimsCountClippedToTheWindow() async throws {
    let bed = try await World.discovered()
    let spec = World.spec()
    let account = Fix.account.publicKey
    let alone = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    try bed.store.recordFilterShape(alone, relay: Fix.relayB, account: account)
    try bed.store.recordCompleted(
      CoverageInterval(relay: Fix.relayB, shape: alone, since: Fix.now - 2 * World.hour, until: Fix.now),
      account: account)
    #expect(await bed.sync.queryCoverage(spec) == [], "a relay the author does not write to counted")

    let home = Filter(authors: [Fix.authors[0].publicKey, Fix.authors[1].publicKey], kinds: [1, 5, 6, 7]).shape
    try bed.store.recordFilterShape(home, relay: Fix.relayA, account: account)
    try bed.store.recordCompleted(
      CoverageInterval(relay: Fix.relayA, shape: home, since: Fix.now - 10 * World.hour, until: Fix.now - World.hour),
      account: account)
    #expect(await bed.sync.queryCoverage(spec) == [spec.since...(Fix.now - World.hour)])

    let tagged = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds, tagValues: ["t": ["x"]]).shape
    try bed.store.recordFilterShape(tagged, relay: Fix.relayA, account: account)
    try bed.store.recordCompleted(
      CoverageInterval(relay: Fix.relayA, shape: tagged, since: Fix.now - World.hour, until: Fix.now), account: account)
    #expect(
      await bed.sync.queryCoverage(spec) == [spec.since...(Fix.now - World.hour)],
      "a tagged claim covers no untagged query")
  }

  /// A lookup and a search record nothing, so they have no coverage, whatever the store holds for their filter.
  @Test func aLookupAndASearchHaveNoCoverage() async throws {
    let bed = try await World.discovered()
    let reader = await World.read(World.spec(), in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    var lookup = World.spec()
    lookup.recordsCoverage = false
    var search = World.spec()
    search.search = "nostr"
    #expect(await bed.sync.queryCoverage(World.spec()).isEmpty == false)
    #expect(await bed.sync.queryCoverage(lookup) == [])
    #expect(await bed.sync.queryCoverage(search) == [])
  }
}
