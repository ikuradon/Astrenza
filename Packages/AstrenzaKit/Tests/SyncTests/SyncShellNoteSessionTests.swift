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
/// closes no session another uses, discovery and a re-role close no session under a running lookup, and a query or a
/// discovery fetch that finds the socket cap full takes the socket of a session lookups alone use.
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
    // The call returns when the lookup ends; the sessions are released, and the re-role runs, after that.
    let rerolled = await spin(
      until: {
        await bed.settle()
        return await bed.sync.pendingReroles.isEmpty
      }, "the re-role never ran")
    guard rerolled else { return }
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
  }

  /// A query's session check holds the input queue, so no input and no timer is handled. The lookup's first wave
  /// asks relay A and the own relay, and is held while it opens boot A's session. Its deadline ends the wave
  /// meanwhile (the timer's work, handled directly), and the second wave starts: relay A was used and left with no
  /// release of the sessions in between. The re-role that waited for the lookup runs all the same.
  @Test func aReroleWaitsForALookupWhoseWaveEndedWhileItWasSent() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 8)
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    await bed.sync.misrole(Fix.relayA)
    await bed.settle()
    let gate = CountingGate(holds: 2)
    await bed.sync.holdSessionChecks { await gate.pass() }
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    guard await spin(until: { await gate.holding == 1 }, "the query's session check was not held") else {
      return await gate.release()
    }
    let call = Notes.call(hints: [Notes.target.id: NoteHints(explicit: [Fix.relayA.string])], in: bed)
    let held = await spin(
      until: { await gate.holding == 2 && Notes.idRequests(bed, on: Fix.relayA) == 1 }, "the first wave was not held")
    guard held, let lookup = await bed.sync.noteLookups.running.first else { return await gate.release() }
    await bed.sync.askRerole(Fix.relayA)
    try #require(await bed.sync.pendingReroles.contains(Fix.relayA), "the re-role did not wait for the lookup")
    await bed.sync.noteLookupExpired(lookup)
    await gate.release()
    let rerolled = await spin(
      until: {
        await bed.settle()
        return await bed.sync.pendingReroles.isEmpty
      }, "the re-role never ran")
    guard rerolled else { return }
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.id]))
    #expect(await QueryWorld.ended(reader, in: bed) == .complete)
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

  // MARK: - Priority

  /// The lookup waits on the silent hint relay in the last socket of four. A query on relay C finds the cap full: it
  /// takes the lookup's socket and completes, and the lookup fails at once, not at its deadline.
  @Test func aQueryTakesTheSocketOfALookup() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 4)
    bed.network.add(Fix.relay(Notes.hint, [Notes.target]) { $0.neverAnswer = true })
    let call = Notes.call(in: bed)
    guard await Self.asked(Notes.hint, in: bed) else { return }
    try #require(await bed.sync.sessions.count == 4, "the cap has room")
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    #expect(await QueryWorld.ended(reader, in: bed) == .complete)
    #expect(Set(reader.storedBeforeEnd.map(\.id)) == Set(Fix.notes(Fix.authors[1], count: 2).map(\.id)))
    // No time passes: a lookup that kept its socket would end only at its deadline.
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.id]))
    #expect(await bed.sync.sessions[Notes.hint] == nil)
  }

  /// The home plan holds three sockets of four and the lookup the last. A background discovery finds the cap full: it
  /// takes the lookup's socket instead of being cut short, and the lookup fails at once.
  @Test func aBackgroundDiscoveryTakesTheSocketOfALookup() async throws {
    let bed = try await Notes.world(socketCap: 4, configureHint: { $0.neverAnswer = true })
    let call = Notes.call(in: bed)
    guard await Self.asked(Notes.hint, in: bed) else { return }
    try #require(await bed.sync.sessions.count == 4, "the cap has room")
    let requestsBefore = await bed.sync.discoveryRequests
    await bed.sync.discover()
    await bed.settle()
    try #require(await bed.sync.discoveryRequests > requestsBefore, "no discovery ran")
    #expect(await bed.sync.discoveryRunning == false, "the discovery did not finish")
    let state = await bed.state
    #expect(!state.notes.contains(.backgroundDiscoveryCutShort), "the discovery found no socket")
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.id]))
  }

  /// Settles until a REQ by id went to the relay.
  static func asked(_ relay: RelayURL, in bed: SyncTestBed, sourceLocation: SourceLocation = #_sourceLocation) async
    -> Bool
  {
    await spin(
      until: {
        await bed.settle()
        return Notes.idRequests(bed, on: relay) == 1
      }, "\(relay) was never asked", sourceLocation: sourceLocation)
  }
}

/// Holds the first `holds` callers to pass it until released; every later caller goes through.
private actor CountingGate {
  private var left: Int
  private var held: [CheckedContinuation<Void, Never>] = []

  init(holds: Int) { left = holds }

  var holding: Int { held.count }

  func pass() async {
    guard left > 0 else { return }
    left -= 1
    await withCheckedContinuation { held.append($0) }
  }

  func release() {
    left = 0
    for continuation in held { continuation.resume() }
    held = []
  }
}
