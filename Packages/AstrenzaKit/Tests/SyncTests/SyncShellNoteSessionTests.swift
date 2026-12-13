import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// By-id lookups beside the other users of sessions (decision 0002, "Resolvers", by-id reads; "Sessions"): a lookup
/// closes no session another uses, and discovery and a re-role close no session under a running lookup.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellNoteSessionTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  /// A query pages on silent relay C while a lookup on the hint relay ends: the lookup's session closes, the query's
  /// stays and the query goes on.
  @Test func aLookupClosesNoSessionAQueryUses() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 5, silentC: true)
    bed.network.add(Fix.relay(Notes.hint, [Notes.target]))
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery, "the query has no session on relay C")
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(found: [Notes.target.id]))
    #expect(await bed.sync.sessions[Notes.hint] == nil, "the lookup's session stayed open")
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the lookup closed the query's session")
    #expect(reader.end == nil, "the query ended with the lookup")
  }

  /// Relay A's session has the discovery role, as a background discovery's swap leaves it, while a lookup asks there:
  /// its re-role waits for the lookup, and runs once the lookup's wave ended at its deadline.
  @Test func aReroleWaitsForALookup() async throws {
    let bed = try await Notes.world()
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    await bed.sync.misrole(Fix.relayA)
    await bed.settle()
    let call = Notes.call(hints: [Notes.target.id: NoteHints(explicit: [Fix.relayA.string])], in: bed)
    let asked = await spin(
      until: {
        await bed.settle()
        return Notes.idRequests(bed, on: Fix.relayA) == 1
      }, "relay A was never asked")
    guard asked else { return }
    await bed.sync.askRerole(Fix.relayA)
    await bed.settle()
    #expect(await bed.sync.pendingReroles.contains(Fix.relayA), "the re-role did not wait for the lookup")
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery)
    #expect(await !bed.sync.noteLookups.running.isEmpty, "the lookup ended with the re-role")
    await bed.advance(by: NoteLookups.deadline)
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.id]))
    #expect(await bed.sync.pendingReroles.isEmpty)
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
  }

  /// A background discovery runs and finishes while a lookup waits on the silent hint relay: discovery closes its own
  /// sessions, not the lookup's.
  @Test func discoveryClosesNoSessionOfARunningLookup() async throws {
    let bed = try await Notes.world(configureHint: { $0.neverAnswer = true })
    let call = Notes.call(in: bed)
    let asked = await spin(
      until: {
        await bed.settle()
        return Notes.idRequests(bed, on: Notes.hint) == 1
      }, "the hint relay was never asked")
    guard asked else { return }
    let requestsBefore = await bed.sync.discoveryRequests
    await bed.sync.discover()
    await bed.settle()
    try #require(await bed.sync.discoveryRequests > requestsBefore, "no discovery ran")
    #expect(await bed.sync.discoveryRunning == false, "the discovery did not finish")
    #expect(await bed.sync.sessions[Notes.hint] == .discovery, "discovery closed the lookup's session")
    #expect(await !bed.sync.noteLookups.running.isEmpty, "the lookup ended with the discovery")
    await bed.advance(by: NoteLookups.deadline)
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.id]))
  }
}
