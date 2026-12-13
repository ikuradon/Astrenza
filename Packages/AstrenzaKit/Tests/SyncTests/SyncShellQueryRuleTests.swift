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

/// The query layer's rules in the shell (decision 0002, "The query stream", "Sessions", "Coverage"): what a stream
/// takes from the store, the sessions others leave it, the sockets it takes, what `stop()` and a cancel end, and what
/// it claims over an event the store did not write.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellQueryRuleTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  static let stranger = TestSigner(label: "shell-query-rule-stranger")
  static let relayD = RelayURL("wss://relay-d.example.com")
  @Sendable static func silent(_ config: inout FakeRelayConfig) { config.neverAnswer = true }

  /// The stranger's notes, from a floor no other query of these tests uses.
  static let strangerSpec = QuerySpec(
    authors: [stranger.publicKey], kinds: SyncConfig().kinds, since: Fix.now - 4 * QueryWorld.hour)

  /// The stranger writes only to relay D, which never answers: its query and pages stay on D's session.
  static func strangerOnRelayD(_ bed: SyncTestBed) async throws {
    bed.network.add(Fix.relay(relayD, configure: silent))
    try await World.storeList(Fix.relayList(stranger, write: [relayD]), in: bed)
  }

  static func store(_ events: [Event], in bed: SyncTestBed) async throws {
    await bed.sync.writer.storeForTest(try events.map { try #require(VerifiedEvent(verifying: $0)) }, from: Fix.bootA)
  }

  // MARK: - The stream

  /// The local result and the stored batches are what the spec's filter matches: its tag and its `until` included.
  @Test func aStreamTakesOnlyWhatTheFilterMatchesTagsAndUntilIncluded() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: Self.silent])
    let author = Fix.authors[0]
    let until = Fix.now - World.hour
    func note(_ age: Int64, tag: String, _ content: String) -> Event {
      author.sign(createdAt: Fix.now - age, kind: 1, tags: [["t", tag]], content: content)
    }
    let before = [note(2 * World.hour, tag: "x", "kept"), note(2 * World.hour, tag: "y", "other tag")]
    try await Self.store(before + [note(60, tag: "x", "after until")], in: bed)
    var spec = World.spec()
    spec.tags = ["t": ["x"]]
    spec.until = until
    let reader = await World.read(spec, in: bed)
    await bed.settle()
    let later = [note(3 * World.hour, tag: "x", "kept later"), note(3 * World.hour, tag: "y", "other tag later")]
    // One batch: what of it matches arrives as one `.stored` update.
    try await Self.store(later + [note(120, tag: "x", "after until later")], in: bed)
    await bed.settle()
    _ = await spin(until: { !reader.stored.isEmpty }, "the matching event of the batch did not arrive")
    #expect(reader.local == [before[0]])
    #expect(reader.stored == [later[0]])
  }

  /// `stop()` ends a stream whose fetch still runs.
  @Test func aStopEndsARunningQuerysStream() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: Self.silent])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(await bed.sync.queryStreams.running.count == 1)
    await bed.sync.stop()
    _ = await spin(until: { reader.finished }, "the stream did not end at the stop")
    #expect(reader.end == nil)
  }

  /// A stream that terminates leaves no store subscription behind.
  @Test func aCancelledStreamLeavesNoStoreSubscription() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: Self.silent])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(await bed.sync.writer.queryFeedCount == 1)
    reader.cancel()
    _ = await spin(until: { await bed.sync.queryStreams.alive.isEmpty }, "the stream did not terminate")
    await bed.settle()
    #expect(await bed.sync.writer.queryFeedCount == 0)
  }

  // MARK: - Sessions

  /// A profile's page that ends closes no session a query still uses.
  @Test func aProfilePageClosesNoSessionAQueryUses() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    try await Self.strangerOnRelayD(bed)
    let reader = await World.read(Self.strangerSpec, in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[Self.relayD] == .discovery)
    let page = Task { await bed.sync.fetchAuthorPage(Self.stranger.publicKey, until: nil) }
    _ = await spin(until: { await !bed.sync.authorWaiters.isEmpty }, "the page did not wait for relay D")
    await bed.settle()
    for id in await bed.sync.authorPages.requests(on: Self.relayD) {
      await bed.sync.authorRequestFinished(id, answered: false)
    }
    _ = await page.value
    await bed.settle()
    #expect(await bed.sync.sessions[Self.relayD] == .discovery, "the page closed the query's session")
    #expect(reader.end == nil, "the query's request ended with the session")
  }

  /// A discovery that ends closes no session a query still uses, though the query opened it with the discovery role.
  @Test func discoveryClosesNoSessionAQueryUses() async throws {
    let bed = try SyncWorld.make()
    try await Self.strangerOnRelayD(bed)
    let reader = await World.read(Self.strangerSpec, in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[Self.relayD] == .discovery)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.state.discovery.phase == .finished)
    #expect(await bed.sync.sessions[Self.relayD] == .discovery, "discovery closed the query's session")
    #expect(reader.end == nil, "the query's request ended with the session")
  }

  /// At the socket cap a query takes no socket from another: discovery keeps both its bootstrap sessions, and the
  /// query's request ends as refused.
  @Test func aQueryTakesNoSocketFromDiscovery() async throws {
    var settings = Fix.settings
    settings.socketCap = 2
    let bed = try SyncWorld.make(configure: [Fix.bootA: Self.silent, Fix.bootB: Self.silent], settings: settings)
    try await Self.strangerOnRelayD(bed)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.sessions == [Fix.bootA: .discovery, Fix.bootB: .discovery])
    let reader = await World.read(Self.strangerSpec, in: bed)
    let end = await World.ended(reader, in: bed)
    #expect(await bed.sync.sessions == [Fix.bootA: .discovery, Fix.bootB: .discovery], "the query took a socket")
    guard case .partial(let reasons) = end else {
      Issue.record("the query did not end partial: \(String(describing: end))")
      return
    }
    #expect(reasons.allSatisfy { if case .stopped(Self.relayD, _) = $0 { true } else { false } })
  }

  // MARK: - Coverage

  /// A batch the store failed to write: the query claims nothing over its events.
  @Test func aQueryClaimsNothingOverAnEventTheStoreDidNotWrite() async throws {
    let bed = try await World.discovered()
    let notes = Fix.notes(Fix.authors[0], count: 3)
    await bed.sync.writer.failWrites(of: [notes[1].id])
    let reader = await World.read(World.spec(), in: bed)
    let end = await World.ended(reader, in: bed)
    #expect(end != nil)
    let coverage = try ShapeCoverage.load(from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA])
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    let covered = coverage.covered(shape, author: Fix.authors[0].publicKey, on: Fix.relayA)
    #expect(!covered.contains { $0.contains(notes[1].createdAt) }, "a claim over an unstored event")
  }
}
