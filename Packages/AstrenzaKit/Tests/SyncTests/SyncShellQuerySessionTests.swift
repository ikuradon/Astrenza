import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The sessions and fetches of queries (decision 0005, "Priority"; decision 0002, "Sync shell"): identical running
/// queries share one fetch, the last stream to leave cancels it, a query takes sockets only within the cap after the
/// home plan and gives them back, the home sync takes them back, a one-slot relay's live stream yields to a query, and
/// retention waits for one.
@Suite(.serialized, .hangCap)
struct SyncShellQuerySessionTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  static var deadline: Interval { .seconds(SyncConfig().queryTimeLimit.milliseconds / 1000) }

  // MARK: - Sharing

  @Test func identicalRunningQueriesShareOneFetch() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let first = await World.read(World.spec(), in: bed)
    await bed.settle()
    let second = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(World.queryRequests(bed) == [Fix.relayA], "one fetch for both streams")
    let since = Fix.now - 2 * World.hour
    let other = await World.read(World.spec(since: since), in: bed)
    await bed.settle()
    #expect(World.queryRequests(bed, since: since) == [Fix.relayA], "another window is another fetch")
    await bed.advance(by: Self.deadline)
    let end = QueryEnd.partial([.stopped(Fix.relayA, .timeLimit)])
    #expect(await World.ended(first, in: bed) == end)
    #expect(await World.ended(second, in: bed) == end)
    #expect(await World.ended(other, in: bed) == end)
  }

  /// Tag values compare by their bytes, as relays compare them: a hashtag precomposed and the same one decomposed,
  /// equal as Swift strings, are two specs with a fetch each.
  @Test func tagValuesThatDifferInBytesAreTwoFetches() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    var composed = World.spec()
    composed.tags = ["t": ["\u{304C}"]]
    var decomposed = World.spec()
    decomposed.tags = ["t": ["\u{304B}\u{3099}"]]
    #expect(composed.tags == decomposed.tags, "the two spellings are no longer equal Swift strings")
    let first = await World.read(composed, in: bed)
    await bed.settle()
    let second = await World.read(decomposed, in: bed)
    await bed.settle()
    #expect(World.queryRequests(bed) == [Fix.relayA, Fix.relayA], "one fetch for each spelling")
    #expect(await bed.sync.queryStreams.running.count == 2)
    #expect(first.end == nil && second.end == nil)
  }

  /// A fetch runs while a stream waits for it: the first stream to leave changes nothing, the last cancels its requests
  /// and the relay's session, which only the query used, closes.
  @Test func theLastStreamToLeaveCancelsTheFetch() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let first = await World.read(World.spec(), in: bed)
    let second = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery)
    #expect(World.queryRequests(bed) == [Fix.relayA])
    first.cancel()
    _ = await spin(until: { await bed.sync.queryStreams.alive.count == 1 })
    await bed.settle()
    #expect(World.queryCloses(bed).isEmpty)
    #expect(await bed.sync.machine?.queries.queries.count == 1)
    second.cancel()
    _ = await spin(until: { await bed.sync.queryStreams.alive.isEmpty })
    await bed.settle()
    #expect(await bed.sync.machine?.queries.queries.isEmpty == true)
    #expect(World.queryCloses(bed) == [Fix.relayA], "the fetch was not cancelled")
    #expect(first.end == nil && second.end == nil, "a cancelled fetch reports no end")
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions[Fix.relayA] == nil, "the query's session stayed open")
  }

  // MARK: - Sockets

  /// The home plan holds all three sockets: relay C gets none, and the query ends partial for it at once.
  @Test func aQueryTakesNoSocketOverTheCap() async throws {
    let bed = try await World.besideHome(socketCap: 3)
    #expect(await bed.sync.sessions.count == 3)
    let reader = await World.read(World.spec(Fix.authors[1]), in: bed)
    let end = await World.ended(reader, in: bed)
    guard case .partial(let reasons) = end, case .stopped(Fix.relayC, _) = reasons.first else {
      Issue.record("\(String(describing: end))")
      return
    }
    #expect(await bed.sync.sessions[Fix.relayC] == nil)
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB], "a home session gave its socket")
  }

  /// With a socket left, relay C gets a discovery-role session for the query, which closes some time after the query
  /// ended, and at once when the app is left; the home plan's relays keep theirs.
  @Test(arguments: [false, true])
  func aQuerySessionClosesOnceNoQueryUsesIt(isLeft: Bool) async throws {
    let bed = try await World.besideHome(socketCap: 4)
    let reader = await World.read(World.spec(Fix.authors[1]), in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(Set(reader.storedBeforeEnd.map(\.id)) == Set(Fix.notes(Fix.authors[1], count: 2).map(\.id)))
    #expect(World.queryRequests(bed).allSatisfy { $0 == Fix.relayC })
    await bed.advance(by: .seconds(29))
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the next question may come")
    if isLeft { await bed.sync.setForeground(false) } else { await bed.advance(by: .seconds(1)) }
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayC] == nil, "the query's session stayed open")
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
  }

  /// A query on relay C runs before the home sync starts, in one of three sockets. The home plan needs all three: it
  /// takes the query's socket, and the query's request there ends at once instead of at its deadline.
  @Test func theHomeSyncTakesTheSocketOfAQuery() async throws {
    let bed = try await World.besideHome(socketCap: 3, start: false, silentC: true)
    let reader = await World.read(World.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery)
    #expect(reader.end == nil)
    await bed.sync.startHome()
    let end = await World.ended(reader, in: bed)
    guard case .partial(let reasons) = end, case .stopped(Fix.relayC, let stop) = reasons.first else {
      Issue.record("\(String(describing: end))")
      return
    }
    #expect(stop != .timeLimit)
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
    #expect(await bed.sync.machine?.plan.relays.count == 3, "the home plan left a socket to the query")
  }

  /// Relay A's session has the discovery role, as a background discovery's swap leaves it, while a query pages there:
  /// its re-role to the plan's role waits, and runs once the query ended.
  @Test func aReroleWaitsForAQuery() async throws {
    let bed = try await World.besideHome(socketCap: 4)
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    await bed.sync.misrole(Fix.relayA)
    await bed.settle()
    let reader = await World.read(World.spec(Fix.authors[0], since: Fix.now - 30 * World.hour), in: bed)
    await bed.settle()
    try #require(await bed.sync.machine?.queries.relays.contains(Fix.relayA) == true, "no query range on relay A")
    await bed.sync.askRerole(Fix.relayA)
    await bed.settle()
    #expect(await bed.sync.pendingReroles.contains(Fix.relayA), "the re-role did not wait for the query")
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery)
    await bed.advance(by: Self.deadline)
    #expect(await World.ended(reader, in: bed) == .partial([.stopped(Fix.relayA, .timeLimit)]))
    await bed.settle()
    #expect(await bed.sync.pendingReroles.isEmpty)
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
  }

  // MARK: - Slots and retention

  /// Relay A allows one subscription and holds the home sync's live stream: the stream yields its slot to the query's
  /// pages and goes out again after them.
  @Test func aOneSlotRelaysStreamYieldsToAQueryAndGoesBackOut() async throws {
    let bed = try await World.besideHome(socketCap: 4, start: false)
    bed.fetcher.set(RelayInformationDocument(maxSubscriptions: 1), for: Fix.relayA)
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.maxSubscriptions = 1 }
    bed.network.store(Fix.notes(Fix.authors[0], count: 4, newest: Fix.now - 20 * World.hour), on: Fix.relayA)
    await bed.sync.startHome()
    await bed.settle()
    try #require(await bed.sync.machine?.relays[Fix.relayA]?.live != nil, "no live stream on relay A")
    let reader = await World.read(World.spec(Fix.authors[0], since: Fix.now - 30 * World.hour), in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(reader.storedBeforeEnd.count == 4, "the older notes")
    await bed.settle()
    #expect(await bed.sync.machine?.relays[Fix.relayA]?.live != nil, "the stream did not go out again")
  }

  /// Retention asked for while a query pages waits until the query ended.
  @Test func retentionWaitsForARunningQuery() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 30 * 86_400, accounts: [Fix.account.publicKey]))
    await bed.settle()
    let ran = { await bed.state.notes.contains { if case .retention = $0 { true } else { false } } }
    #expect(await ran() == false, "retention ran while a query paged")
    await bed.advance(by: Self.deadline)
    #expect(await World.ended(reader, in: bed) != nil)
    await bed.settle()
    #expect(await ran(), "retention did not run after the query")
  }
}

extension Sync {
  /// Tests: the relay's session is opened again with the discovery role, as a background discovery's swap leaves it.
  func misrole(_ relay: RelayURL) async {
    await closeSession(relay)
    _ = await ensureSession(relay, role: .discovery)
    await enqueue(.sync(.sessionReplaced(relay)))
  }

  /// Tests: the relay's session is to be opened again with its plan role.
  func askRerole(_ relay: RelayURL) async {
    pendingReroles.insert(relay)
    await reroleSessions()
  }
}
