import AstrenzaCore
import FakeRelay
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

/// The by-id reads of quoted and reposted notes on the sync shell (decision 0002, "Resolvers", by-id reads): sessions as
/// queries take them, sharing, the wave deadline, and nothing recorded as coverage. What a relay sends that was not
/// asked for, or does not verify, is never stored.
@Suite(.serialized, .hangCap)
struct SyncShellNoteTests {
  typealias Fix = SyncFixtures

  static let hint = RelayURL("wss://note-hint.example.com")
  static let stranger = TestSigner(label: "shell-note-stranger")
  static let target = stranger.sign(createdAt: Fix.now - 50_000, kind: 1, content: "the quoted note")

  /// One follow (author 0, relays A and B) and the own relay planned in three sockets of `socketCap`, and a hint relay
  /// outside the plan holding `onHint`.
  static func world(
    socketCap: Int = 8, start: Bool = true, onHint: [Event] = [target],
    configureHint: (inout FakeRelayConfig) -> Void = { _ in }, adjust: (inout SyncSettings) -> Void = { _ in }
  ) async throws -> SyncTestBed {
    let bed = try SyncWorld.twoRelays(budget: 3) {
      $0.socketCap = socketCap
      adjust(&$0)
    }
    bed.network.add(Fix.relay(hint, onHint, configure: configureHint))
    if start {
      await bed.discoverAndStart()
    } else {
      await bed.sync.discover()
      await bed.settle()
    }
    return bed
  }

  static func hints(_ id: PostName = target.postName, author: PublicKey? = nil) -> [PostName: NoteHints] {
    [id: NoteHints(explicit: [hint.string], author: author)]
  }

  /// Starts a lookup and settles the network until the call returned, then returns its result. No lookup running is no
  /// end: the call may not have started one yet.
  static func lookUp(
    _ ids: [PostName] = [target.postName], hints: [PostName: NoteHints] = hints(), tapped: Bool = false,
    in bed: SyncTestBed
  ) async -> NoteLookupResult {
    await returned(call(ids, hints: hints, tapped: tapped, in: bed), in: bed) ?? NoteLookupResult()
  }

  /// Calls `lookUpNotes` in a task of its own. The test reads the result through `returned`, never by awaiting the
  /// task: a call that never returns would hold the test past its time limit.
  static func call(
    _ ids: [PostName] = [target.postName], hints: [PostName: NoteHints] = hints(), tapped: Bool = false,
    in bed: SyncTestBed
  ) -> NoteLookupCall {
    let result = NoteLookupCall()
    Task { await result.set(await bed.sync.lookUpNotes(ids, hints: hints, tapped: tapped)) }
    return result
  }

  /// The call's result once it returned, settling the network in between unless `settling` is false; nil, with an
  /// issue, when the time limit came first.
  static func returned(
    _ call: NoteLookupCall, in bed: SyncTestBed, settling: Bool = true, _ comment: Comment = "the lookup did not end",
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> NoteLookupResult? {
    let ended = await spin(
      until: {
        if settling { await bed.settle() }
        return await call.value != nil
      }, comment, sourceLocation: sourceLocation)
    return ended ? await call.value : nil
  }

  /// The REQs sent to a relay that ask for notes by id.
  static func idRequests(_ bed: SyncTestBed, on relay: RelayURL) -> Int {
    var sockets: Set<Int> = []
    for case .open(let socket, let url) in bed.transport.actions where RelayURL(url) == relay { sockets.insert(socket) }
    return bed.transport.actions.filter { action in
      guard case .send(let socket, let text) = action else { return false }
      return sockets.contains(socket) && text.hasPrefix(#"["REQ","#) && text.contains(#""ids":["#)
    }.count
  }

  /// A lookup asks the hint relay on a session of its own, within the socket cap, which closes some time after; the home
  /// plan's sessions stay as they were.
  @Test func aNoteOnItsHintRelayIsStoredOnASessionThatClosesAfter() async throws {
    let bed = try await Self.world()
    #expect(await bed.sync.sessions[Self.hint] == nil)
    let result = await Self.lookUp(in: bed)
    #expect(result == NoteLookupResult(found: [Self.target.postName]))
    #expect(try bed.store.event(id: Self.target.id)?.content == "the quoted note")
    #expect(Self.idRequests(bed, on: Self.hint) == 1)
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions[Self.hint] == nil, "the lookup's session stayed open")
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
  }

  /// No filter shape and no coverage is recorded for a request by id, on any relay it went to. The mutant records them
  /// as a page would, and the check must find it.
  @Test func aLookupRecordsNoShapeAndNoCoverage() async throws {
    #expect(try await Self.idShapesRecorded(mutant: nil).isEmpty)
    #expect(!(try await Self.idShapesRecorded(mutant: .recordsShape)).isEmpty)
  }

  static func idShapesRecorded(mutant: NoteLookupMutant?) async throws -> [String] {
    let bed = try await Self.world()
    await bed.sync.setNoteLookupMutant(mutant)
    _ = await Self.lookUp(hints: Self.hints(author: Self.stranger.publicKey), in: bed)
    var found: [String] = []
    for relay in [Self.hint, Fix.own, Fix.bootA, Fix.bootB, Fix.relayA, Fix.relayB] {
      for shape in try bed.store.filterShapes(relay: relay, account: Fix.account.publicKey) {
        let deletions = shape.kinds == [5] && shape.tagValues["e"] != nil
        if shape.ids != nil || deletions { found.append("\(relay) shape \(shape)") }
        let covered = try bed.store.completedIntervals(relay: relay, shape: shape, account: Fix.account.publicKey)
        if (shape.ids != nil || deletions) && !covered.isEmpty { found.append("\(relay) coverage \(covered)") }
      }
    }
    return found
  }

  /// The home plan holds every socket the cap allows: the lookup gets no session on the hint relay, and the note fails.
  @Test func aFullSocketCapLeavesTheHintRelayUnasked() async throws {
    let bed = try await Self.world(socketCap: 3)
    #expect(await bed.sync.sessions.count == 3)
    let result = await Self.lookUp(in: bed)
    #expect(result == NoteLookupResult(failed: [Self.target.postName]))
    #expect(await bed.sync.sessions[Self.hint] == nil)
    #expect(Self.idRequests(bed, on: Self.hint) == 0)
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB], "a home session gave its socket")
  }

  /// A lookup waits on a silent hint relay before the home sync starts. The home plan needs every socket: it takes the
  /// lookup's, and the request there ends at once, not at the deadline.
  @Test func theHomeSyncTakesTheSocketOfALookup() async throws {
    let bed = try await Self.world(socketCap: 3, start: false, configureHint: { $0.neverAnswer = true })
    let lookup = Self.call(in: bed)
    let asked = await spin(
      until: {
        await bed.settle()
        return Self.idRequests(bed, on: Self.hint) == 1
      }, "the hint relay was never asked")
    guard asked else { return }
    try #require(await bed.sync.sessions[Self.hint] == .discovery)
    #expect(await !bed.sync.noteLookups.running.isEmpty)
    await bed.sync.startHome()
    // No time passes: a lookup that waited for its deadline would never return.
    let result = await Self.returned(lookup, in: bed, "the lookup waited for its deadline")
    #expect(result == NoteLookupResult(failed: [Self.target.postName]))
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
  }

  /// Relay A allows one subscription and holds the home sync's live stream. The lookup does not make the stream yield:
  /// its request waits for the slot until the wave's deadline cancels it, and the note fails.
  @Test func aOneSlotRelayWithTheLiveStreamEndsAtTheDeadline() async throws {
    let bed = try SyncWorld.make()
    bed.fetcher.set(RelayInformationDocument(maxSubscriptions: 1), for: Fix.relayA)
    await bed.discoverAndStart()
    #expect(await bed.state.relays[Fix.relayA]?.liveSince != nil, "no live stream holds relay A's slot")
    let hints = [Self.target.postName: NoteHints(explicit: [Fix.relayA.string])]
    let lookup = Self.call(hints: hints, in: bed)
    guard await spin(until: { await !bed.sync.noteLookups.running.isEmpty }) else { return }
    await bed.settle()
    await bed.advance(by: .milliseconds(NoteLookups.deadline.milliseconds - 1))
    #expect(await bed.sync.noteLookups.running.count == 1, "the lookup ended before its deadline")
    await bed.advance(by: .milliseconds(1))
    // Without the deadline the lookup would wait for good: fail on that instead of waiting with it.
    let result = await Self.returned(lookup, in: bed, "no deadline ended the lookup")
    #expect(result == NoteLookupResult(failed: [Self.target.postName]))
    #expect(await bed.state.relays[Fix.relayA]?.liveSince != nil, "the live stream yielded to the lookup")
  }

  /// A relay that answers a request by id with a validly signed event of another id: the event is outside the
  /// request's filter, so it is never stored and no `event_seen` row names it, the diagnostics name it, and the note
  /// asked for is not found (every relay asked answered without it).
  @Test func anEventOfAnotherIdIsNeverStored() async throws {
    let other = Self.stranger.sign(createdAt: Fix.now - 40_000, kind: 1, content: "not asked for")
    let bed = try await Self.world(onHint: [], configureHint: { $0.unaskedEvents = [other] })
    let result = await Self.lookUp(in: bed)
    #expect(result == NoteLookupResult(notFound: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) >= 1)
    #expect(try bed.store.event(id: other.id) == nil)
    #expect(try bed.store.relays(seen: other.id).isEmpty)
    let notices = await bed.state.relays[Self.hint]?.notices ?? []
    #expect(notices.contains { $0.contains("eventOutsideFilter") && $0.contains(other.id.hex) }, "\(notices)")
  }

  /// A copy of the note asked for whose content was changed keeps the id and signature but does not verify: it is never
  /// stored.
  @Test func aNoteThatDoesNotVerifyIsNeverStored() async throws {
    let target = Self.target
    let forged = Event(
      id: target.id, pubkey: target.pubkey, createdAt: target.createdAt, kind: target.kind, tags: target.tags,
      content: "forged text", sig: target.sig)
    let bed = try await Self.world(onHint: [forged])
    let result = await Self.lookUp(in: bed)
    #expect(result.found.isEmpty)
    #expect(try bed.store.event(id: target.id) == nil)
  }

  /// A picture post is found like a note. A follow list a post quotes would count as that person's once it is stored: it
  /// is not asked for, and does not come in when a relay sends it all the same.
  @Test func otherPostsAreFoundByTheirIdAndAFollowListIsNot() async throws {
    let picture = Self.stranger.sign(createdAt: Fix.now - 40_000, kind: 20, content: "pictures")
    let follows = Self.stranger.sign(createdAt: Fix.now - 30_000, kind: 3, content: "")
    let bed = try await Self.world(onHint: [picture, follows]) { $0.unaskedEvents = [follows] }
    let result = await Self.lookUp(
      [picture.postName, follows.postName],
      hints: Self.hints(picture.postName).merging(Self.hints(follows.postName)) { $1 }, in: bed)
    #expect(result.found == [picture.postName])
    #expect(try bed.store.event(id: follows.id) == nil)
  }

  /// The deletions of a note whose author a reference names come with it, by that author.
  @Test func theNamedAuthorsDeletionComesWithTheNote() async throws {
    let deletion = Self.stranger.sign(
      createdAt: Fix.now - 1_000, kind: 5, tags: [["e", Self.target.id.hex]], content: "")
    let bed = try await Self.world(onHint: [Self.target, deletion])
    _ = await Self.lookUp(hints: Self.hints(author: Self.stranger.publicKey), in: bed)
    #expect(try bed.store.event(id: deletion.id) != nil)
  }

  /// Two calls for one note while it is asked share one request; a note the store holds is found without one.
  @Test func aNoteIsAskedOnceAndAStoredNoteNotAtAll() async throws {
    let bed = try await Self.world(configureHint: { $0.neverAnswer = true })
    let first = Self.call(in: bed)
    guard await spin(until: { await !bed.sync.noteLookups.running.isEmpty }) else { return }
    let second = Self.call(in: bed)
    // Both calls wait for the one lookup before the hint relay answers.
    guard await spin(until: { await bed.sync.noteReaders.values.reduce(0, +) == 2 }) else { return }
    await bed.settle()
    await bed.answerHeld(on: Self.hint)
    #expect(await Self.returned(first, in: bed) == NoteLookupResult(found: [Self.target.postName]))
    #expect(await Self.returned(second, in: bed) == NoteLookupResult(found: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 1)
    #expect(await Self.lookUp(in: bed) == NoteLookupResult(found: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 1)
  }

  /// Own-relays mode asks only the own read relays: the hint relay is never asked, and the note is not found there.
  @Test func ownRelaysModeNeverAsksTheHintRelay() async throws {
    let bed = try await Self.world(adjust: { $0.mode = .ownRelays })
    let result = await Self.lookUp(in: bed)
    #expect(result == NoteLookupResult(notFound: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 0)
    #expect(Self.idRequests(bed, on: Fix.own) == 1)
  }

  /// Mobile data mode asks only relays with a session, in one wave: no session opens for the hint relay.
  @Test func mobileDataModeAsksOnlyOpenSessions() async throws {
    let bed = try await Self.world()
    await bed.sync.setMobileData(true)
    await bed.settle()
    let result = await Self.lookUp(in: bed)
    #expect(result == NoteLookupResult(notFound: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 0)
    #expect(await bed.sync.sessions[Self.hint] == nil)
  }

  /// R7: the tap on a card's load button in mobile data mode runs the full plan: the hint relay gets a session of its
  /// own, and the note is found there.
  @Test func aTappedLookupInMobileDataModeRunsTheFullPlan() async throws {
    let bed = try await Self.world()
    await bed.sync.setMobileData(true)
    await bed.settle()
    let result = await Self.lookUp(tapped: true, in: bed)
    #expect(result == NoteLookupResult(found: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 1)
  }

  /// R7: a tap whose note a mobile data lookup is already asking for waits for it, then asks again with the full plan:
  /// the automatic lookup ends not found, the tap finds the note on the hint relay.
  @Test func aTapWaitingForAMobileDataLookupThenRunsTheFullPlan() async throws {
    let bed = try await Self.world()
    await bed.sync.setMobileData(true)
    await bed.settle()
    let automatic = Self.call(in: bed)
    #expect(await spin(until: { await !bed.sync.noteLookups.running.isEmpty }))
    let tapped = Self.call(tapped: true, in: bed)
    #expect(await spin(until: { await bed.sync.noteReaders.values.reduce(0, +) == 2 }), "the tap did not wait")
    #expect(
      await Self.returned(tapped, in: bed, "the tap did not end") == NoteLookupResult(found: [Self.target.postName]))
    #expect(await Self.returned(automatic, in: bed) == NoteLookupResult(notFound: [Self.target.postName]))
    #expect(Self.idRequests(bed, on: Self.hint) == 1)
  }

  /// `stop()` wakes a call that waits for its lookup's end: the note fails. A call after the stop returns at once.
  @Test func aLookupEndsWhenTheSyncStops() async throws {
    let bed = try await Self.world(configureHint: { $0.neverAnswer = true })
    let lookup = Self.call(in: bed)
    let waits = await spin(
      until: {
        await bed.settle()
        return await !bed.sync.noteWaiters.isEmpty
      }, "the call never waited for its lookup")
    guard waits else { return }
    await bed.sync.stop()
    let result = await Self.returned(lookup, in: bed, settling: false, "the stop did not wake the call")
    #expect(result == NoteLookupResult(failed: [Self.target.postName]))
    #expect(await Self.returned(Self.call(in: bed), in: bed, settling: false)?.failed == [Self.target.postName])
  }
}

/// What a task's `lookUpNotes` returned, once it did.
actor NoteLookupCall {
  var value: NoteLookupResult?

  func set(_ value: NoteLookupResult) { self.value = value }
}
