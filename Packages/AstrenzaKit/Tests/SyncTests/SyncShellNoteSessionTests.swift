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
@Suite(.serialized, .hangCap)
struct SyncShellNoteSessionTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  /// A query pages on silent relay C while a lookup on the hint relay ends: the lookup's session closes some time after,
  /// the query's stays.
  @Test func aLookupClosesNoSessionAQueryUses() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 5, silentC: true)
    bed.network.add(Fix.relay(Notes.hint, [Notes.target]))
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery, "the query has no session on relay C")
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(found: [Notes.target.postName]))
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the lookup closed the query's session")
    #expect(reader.end == nil, "the query ended with the lookup")
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions[Notes.hint] == nil, "the lookup's session stayed open")
  }

  /// Relay A's session has the discovery role, as a background discovery's swap leaves it, while a lookup asks there:
  /// its re-role waits for the lookup, and runs once the lookup's wave ended at its deadline.
  @Test func aReroleWaitsForALookup() async throws {
    let bed = try await Notes.world()
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    await bed.sync.misrole(Fix.relayA)
    await bed.settle()
    let call = Notes.call(hints: [Notes.target.postName: NoteHints(explicit: [Fix.relayA.string])], in: bed)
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
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
    // The call returns when the lookup ends; the sessions are released, and the re-role runs, after that.
    let rerolled = await spin(
      until: {
        await bed.settle()
        return await bed.sync.pendingReroles.isEmpty
      }, "the re-role never ran")
    guard rerolled else { return }
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
  }

  /// Relay A's session has the discovery role. The lookup's first wave, the input queue's work, asks relay A and the
  /// own relay, and is held while it opens boot A's session, so no input and no timer is handled. The wave's deadline
  /// is handled directly meanwhile, and the second wave starts: relay A was used and left with no release of the
  /// sessions in between. The re-role that waited for the lookup runs all the same.
  @Test func aReroleWaitsForALookupWhoseWaveEndedWhileItWasSent() async throws {
    let bed = try await Notes.world()
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    await bed.sync.misrole(Fix.relayA)
    await bed.settle()
    let gate = CountingGate(holds: 1)
    await bed.sync.holdSessionChecks { await gate.pass() }
    let call = Notes.call(hints: [Notes.target.postName: NoteHints(explicit: [Fix.relayA.string])], in: bed)
    let held = await spin(
      until: { await gate.holding == 1 && Notes.idRequests(bed, on: Fix.relayA) == 1 }, "the first wave was not held")
    guard held, let lookup = await bed.sync.noteLookups.running.first else { return await gate.release() }
    guard await bed.sync.pumping else {
      Issue.record("the first wave is not the input queue's work")
      return await gate.release()
    }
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
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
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
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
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
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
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
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
  }

  /// A hint relay whose URL sorts after relay C's: sorted by URL alone, a query's session on relay C comes first.
  static let lateHint = RelayURL("wss://relay-z.example.com")

  /// A query pages on silent relay C and a lookup asks there too, on its session, and on a silent relay that sorts
  /// after C, in the last socket of five. A second query, on silent relay D, finds the cap full: it takes the socket
  /// the lookup alone uses, never relay C's, which the first query uses.
  @Test func aQueryTakesNoSocketAnotherQueryUses() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 5, silentC: true)
    bed.network.add(Fix.relay(Self.lateHint, [Notes.target]) { $0.neverAnswer = true })
    try await SyncShellQueryRuleTests.strangerOnRelayD(bed)
    let first = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery, "the query has no session on relay C")
    _ = Notes.call(
      hints: [Notes.target.postName: NoteHints(explicit: [Fix.relayC.string, Self.lateHint.string])], in: bed)
    guard await Self.asked(Self.lateHint, in: bed) else { return }
    try #require(Notes.idRequests(bed, on: Fix.relayC) == 1, "the lookup did not ask relay C")
    try #require(await bed.sync.sessions.count == 5, "the cap has room")
    let second = await QueryWorld.read(SyncShellQueryRuleTests.strangerSpec, in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[SyncShellQueryRuleTests.relayD] == .discovery, "the second query got no session")
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the second query took the first one's socket")
    #expect(await bed.sync.sessions[Self.lateHint] == nil, "the lookup kept its socket")
    #expect(first.end == nil, "the first query ended")
    #expect(second.end == nil, "the second query ended")
  }

  /// The home plan holds three sockets of five, a query pages on silent relay C and a lookup waits on a silent relay
  /// that sorts after C. The home sync needs a socket for another relay (with the discovery role, outside the relay
  /// budget): it takes the lookup's, not the query's.
  @Test func theHomeSyncTakesTheSocketOfALookupBeforeAQuerys() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 5, silentC: true)
    bed.network.add(Fix.relay(Self.lateHint, [Notes.target]) { $0.neverAnswer = true })
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery, "the query has no session on relay C")
    let call = Notes.call(hints: [Notes.target.postName: NoteHints(explicit: [Self.lateHint.string])], in: bed)
    guard await Self.asked(Self.lateHint, in: bed) else { return }
    try #require(await bed.sync.sessions.count == 5, "the cap has room")
    #expect(await bed.sync.ensureHomeSessionAsQueuedWork(Fix.bootA, role: .discovery))
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the home sync took the query's socket")
    let taken = await bed.sync.sessions[Self.lateHint] == nil
    #expect(taken, "the lookup kept its socket")
    guard taken else { return }
    await bed.settle()
    #expect(reader.end == nil, "the query ended")
    // No time passes: a lookup that kept its socket would end only at its deadline.
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
  }

  /// Six sockets: the home plan holds three, a background discovery's fetches on the silent bootstrap relays two and a
  /// lookup on the silent hint relay the last (it asks silent boot A too, on discovery's session). The home sync needs
  /// a socket for another relay: it takes the lookup's, and the discovery goes on, not cut short.
  @Test func theHomeSyncTakesTheSocketOfALookupBeforeABusyDiscoverys() async throws {
    let bed = try await SyncShellSharedSessionTests.twoRelaysLaunched(silent: [Fix.bootA, Fix.bootB]) {
      $0.socketCap = 6
    }
    bed.network.add(Fix.relay(Notes.hint, [Notes.target]) { $0.neverAnswer = true })
    bed.network.add(Fix.relay(Fix.relayC))
    try #require(
      await Set(bed.sync.discoveryFetches.values) == [Fix.bootA, Fix.bootB], "a boot relay has no discovery fetch")
    let call = Notes.call(in: bed)
    guard await Self.asked(Notes.hint, in: bed) else { return }
    try #require(await bed.sync.sessions.count == 6, "the cap has room")
    #expect(await bed.sync.ensureHomeSessionAsQueuedWork(Fix.relayC, role: .discovery))
    await bed.settle()
    #expect(await Set(bed.sync.discoveryFetches.values) == [Fix.bootA, Fix.bootB], "a discovery fetch ended")
    #expect(await !bed.sync.discoveryCutShort, "the home sync cut the discovery short")
    #expect(await bed.sync.sessions[Notes.hint] == nil, "the lookup kept its socket")
    #expect(await !bed.sync.noteLookups.relays.contains(Notes.hint), "the lookup's request there did not end")
    // Both waves end at their deadlines: the silent boot relays are the lookup's other candidates.
    await bed.advance(by: NoteLookups.deadline)
    await bed.advance(by: NoteLookups.deadline)
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
  }

  /// Five sockets: the home plan holds three, an idle discovery session on relay C, which no lookup asks, holds one,
  /// and a lookup waits on the silent hint relay in the last. The home sync needs a socket for relay D: it takes the
  /// idle session's, and the lookup keeps its own.
  @Test func theHomeSyncTakesTheSocketOfAnIdleDiscoverySessionBeforeALookups() async throws {
    let bed = try await Notes.world(socketCap: 5, configureHint: { $0.neverAnswer = true })
    bed.network.add(Fix.relay(Fix.relayC))
    bed.network.add(Fix.relay(SyncShellQueryRuleTests.relayD))
    try #require(await bed.sync.ensureSession(Fix.relayC, role: .discovery), "relay C got no session")
    let call = Notes.call(in: bed)
    guard await Self.asked(Notes.hint, in: bed) else { return }
    try #require(await bed.sync.discoveryOnlySessions == [Fix.relayC], "relay C's session is not discovery's alone")
    try #require(await bed.sync.sessions.count == 5, "the cap has room")
    #expect(await bed.sync.ensureHomeSessionAsQueuedWork(SyncShellQueryRuleTests.relayD, role: .discovery))
    #expect(await bed.sync.sessions[Fix.relayC] == nil, "the idle discovery session kept its socket")
    #expect(await bed.sync.sessions[Notes.hint] == .discovery, "the home sync took the lookup's socket")
    await bed.advance(by: NoteLookups.deadline)
    await bed.advance(by: NoteLookups.deadline)
    #expect(await Notes.returned(call, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
  }

  /// Six sockets: the home plan holds three, a query pages on silent relay C and a discovery's fetches on the silent
  /// bootstrap relays hold the last two. The home sync needs a socket for relay D: it takes a busy discovery session's,
  /// not the query's, and the query goes on.
  @Test func theHomeSyncTakesTheSocketOfABusyDiscoverySessionBeforeAQuerys() async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 6, silentC: true)
    bed.network.add(Fix.relay(SyncShellQueryRuleTests.relayD))
    let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    try #require(await bed.sync.sessions[Fix.relayC] == .discovery, "the query has no session on relay C")
    SyncShellSharedSessionTests.silence([Fix.bootA, Fix.bootB], in: bed)
    await bed.sync.discover()
    await bed.settle()
    try #require(
      await Set(bed.sync.discoveryFetches.values) == [Fix.bootA, Fix.bootB], "a boot relay has no discovery fetch")
    try #require(await bed.sync.sessions.count == 6, "the cap has room")
    #expect(await bed.sync.ensureHomeSessionAsQueuedWork(SyncShellQueryRuleTests.relayD, role: .discovery))
    #expect(await bed.sync.sessions[Fix.relayC] == .discovery, "the home sync took the query's socket")
    await bed.settle()
    #expect(reader.end == nil, "the query ended")
  }

  static let secondHint = RelayURL("wss://note-hint-2.example.com")
  static let secondTarget = Notes.stranger.sign(createdAt: Fix.now - 40_000, kind: 1, content: "another quoted note")

  /// The home plan holds three sockets of four and a lookup on the silent hint relay the last. The home sync takes the
  /// lookup's socket for relay D, and a second lookup, of a note on another silent relay, starts while the pool closes
  /// the lookup's session: its first wave waits in the input queue, and the socket goes to the home sync.
  @Test func aLookupStartedWhileTheHomeSyncTakesASocketWaitsForIt() async throws {
    let bed = try await Notes.world(socketCap: 4, configureHint: { $0.neverAnswer = true })
    bed.network.add(Fix.relay(Self.secondHint, [Self.secondTarget]) { $0.neverAnswer = true })
    bed.network.add(Fix.relay(SyncShellQueryRuleTests.relayD))
    let first = Notes.call(in: bed)
    guard await Self.asked(Notes.hint, in: bed) else { return }
    try #require(await bed.sync.sessions.count == 4, "the cap has room")
    let gate = CountingGate(holds: 1)
    await bed.sync.holdSessionCloses { await gate.pass() }
    let take = Task { await bed.sync.ensureHomeSessionAsQueuedWork(SyncShellQueryRuleTests.relayD, role: .discovery) }
    guard await spin(until: { await gate.holding == 1 }, "the home sync closed no session") else {
      return await gate.release()
    }
    try #require(await bed.sync.sessions[Notes.hint] == nil, "the home sync took another socket")
    let second = Notes.call(
      [Self.secondTarget.postName], hints: [Self.secondTarget.postName: NoteHints(explicit: [Self.secondHint.string])],
      in: bed)
    // Each call waits for its lookup's end, the second one after its first wave, if any, was sent.
    guard await spin(until: { await bed.sync.noteWaiters.count == 2 }, "the second lookup did not start") else {
      return await gate.release()
    }
    await gate.release()
    #expect(await take.value, "the home sync got no session")
    #expect(await bed.sync.sessions[SyncShellQueryRuleTests.relayD] == .discovery)
    #expect(await bed.sync.sessions[Self.secondHint] == nil, "the second lookup took the freed socket")
    await bed.advance(by: NoteLookups.deadline)
    await bed.advance(by: NoteLookups.deadline)
    #expect(await Notes.returned(second, in: bed) == NoteLookupResult(failed: [Self.secondTarget.postName]))
    #expect(await Notes.returned(first, in: bed) == NoteLookupResult(failed: [Notes.target.postName]))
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

extension Sync {
  /// Tests: a home session asked for as the input queue's work asks for it (a replan's): what comes meanwhile, such as
  /// the next wave of a lookup whose session closed, waits in the queue until it is open.
  func ensureHomeSessionAsQueuedWork(_ relay: RelayURL, role: RelayRole) async -> Bool {
    precondition(!pumping, "the queue is pumped already")
    pumping = true
    let opened = await ensureHomeSession(relay, role: role)
    pumping = false
    await pump()
    return opened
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
