import AstrenzaCore
import FakeRelay
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import Synchronization
import Testing

@testable import Store
@testable import Sync
@testable import SyncCore

/// The sync shell's store, retention, route and session-limit rules on fake relays and an in-memory GRDB store
/// (decision 0002, M2b-5b shell rules).
@Suite(.serialized, .hangCap)
struct SyncShellRecoveryTests {
  typealias Fix = SyncFixtures

  // MARK: - Stored events

  /// A timeline's feed: every event the store inserted comes once, after its write, and an event a second relay
  /// brings again does not come again.
  @Test func storedEventsListEachInsertedEventOnce() async throws {
    let notes = Fix.notes(Fix.authors[0], count: 3, step: 100)
    let bed = try SyncWorld.twoRelays(budget: 5)
    let stream = await bed.sync.storedEvents()
    await bed.discoverAndStart()
    let verified = try notes.map { try #require(VerifiedEvent(verifying: $0)) }
    _ = try bed.store.insert(verified, from: Fix.relayB)
    await bed.sync.writer.storeForTest(verified, from: Fix.relayA)
    let feed = try #require(
      VerifiedEvent(verifying: Fix.authors[0].sign(createdAt: Fix.now - 1, kind: 1, content: "feed")))
    await bed.sync.writer.storeForTest([feed], from: Fix.relayA)
    var seen: [EventID] = []
    for await batch in stream {
      for event in batch {
        #expect((try? bed.store.event(id: event.id)) != nil)
        seen.append(event.id)
      }
      if batch.contains(where: { $0.content == "feed" }) { break }
    }
    #expect(Set(seen).count == seen.count, "an event came twice")
    #expect(!seen.contains { id in notes.contains { $0.id == id } }, "a duplicate write came")
  }

  // MARK: - Store failure

  /// The write batch that holds a failing event fails whole: `storeFailed` names its events, they reach the machine as
  /// unstored, and no coverage covers an event that was never stored.
  @Test func noCoverageIsRecordedOverEventsTheStoreDidNotWrite() async throws {
    let notes = Fix.notes(Fix.authors[0], count: 3, step: 100)
    let bed = try SyncWorld.make(notes: [0: notes])
    await bed.sync.writer.failWrites(of: [notes[1].id])
    await bed.discoverAndStart()
    let state = await bed.state
    let unstored = notes.filter { (try? bed.store.event(id: $0.id)) == nil }
    // Later pages and the live stream bring the other events of the failed batch again, and they are stored then.
    #expect(unstored.map(\.id) == [notes[1].id])
    #expect((state.relays[Fix.relayA]?.unstored ?? 0) >= 1)
    #expect(state.notes.contains { if case .storeFailed(Fix.relayA, _, _) = $0 { true } else { false } })
    let coverage = try CoverageSnapshot.load(
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    let covered = coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA)
    for event in unstored {
      #expect(!covered.contains { $0.contains(event.createdAt) }, "\(covered)")
      #expect(state.gaps.contains { $0.contains(event.createdAt) }, "an unstored second stays a gap")
    }
  }

  /// Relays A and B send the same note in one verification batch and both writes fail. The pool reports, in one batch,
  /// every `storeFailed` before every `events` (the order `IngestWorker` emits): both ranges learn that the note was
  /// not stored, and neither records coverage over it.
  @Test func everyRangeThatGotAnUnstoredEventLearnsIt() async throws {
    let note = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 1, content: "shell duplicate")
    let bed = try SyncWorld.twoRelays(budget: 5, neverAnswer: true)
    await bed.discoverAndStart()
    let machine = try #require(await bed.sync.machine)
    let rangeA = try #require(machine.ranges.values.first { $0.relay == Fix.relayA })
    let rangeB = try #require(machine.ranges.values.first { $0.relay == Fix.relayB })
    let pageA = try #require(rangeA.outstanding.keys.first)
    let pageB = try #require(rangeB.outstanding.keys.first)
    let keyA = SessionKey(relay: Fix.relayA, account: Fix.account.publicKey)
    let keyB = SessionKey(relay: Fix.relayB, account: Fix.account.publicKey)
    let verified = try #require(VerifiedEvent(verifying: note))
    await bed.sync.enqueue(
      .pool([
        .storeFailed(Fix.relayA, [note.id], "full"), .storeFailed(Fix.relayB, [note.id], "full"),
        .events(keyA, pageA, [verified]), .events(keyB, pageB, [verified]),
      ]))
    let after = try #require(await bed.sync.machine)
    #expect(after.ranges[rangeA.id]?.unstoredNewest == note.createdAt)
    #expect(after.ranges[rangeB.id]?.unstoredNewest == note.createdAt)
    // Every page ends with EOSE (the confirming pages empty): each range completes, cut above the note.
    let eose = RequestOutcome(ends: [.eose(hints: nil)])
    for _ in 0..<10 {
      guard let ranges = await bed.sync.machine?.ranges.values, !ranges.isEmpty else { break }
      let ends = ranges.flatMap { range in
        range.outstanding.keys.map { PoolEvent.finished(range.relay == Fix.relayA ? keyA : keyB, $0, eose) }
      }
      await bed.sync.enqueue(.pool(ends))
    }
    #expect(await bed.sync.machine?.ranges.isEmpty == true)
    let stored = try CoverageSnapshot.load(
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA, Fix.relayB], kinds: SyncConfig().kinds)
    for relay in [Fix.relayA, Fix.relayB] {
      let covered = stored.covered(Fix.authors[0].publicKey, on: relay)
      #expect(!covered.isEmpty, "\(relay) recorded the part above the note")
      #expect(!covered.contains { $0.contains(note.createdAt) }, "\(relay): \(covered)")
    }
    #expect(await bed.sync.unstored.isEmpty, "the batch's failed ids are cleared after it")
  }

  /// The failed ids of a discovery batch are dropped with the batch: they never pile up.
  @Test func theFailedIdsOfADiscoveryBatchDoNotPileUp() async throws {
    let bed = try SyncWorld.make()
    let note = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 1, content: "shell discovery")
    await bed.sync.enqueue(.pool([.storeFailed(Fix.bootA, [note.id], "full")]))
    #expect(await bed.sync.unstored.isEmpty)
  }

  /// The notes are a bounded list: past the limit the oldest go.
  @Test func theNotesKeepOnlyTheNewest() async throws {
    let bed = try SyncWorld.make()
    let total = SyncState.noteLimit + 10
    for count in 1...total {
      await bed.sync.enqueue(.pool([.storeFailed(Fix.relayA, [], "failure \(count)")]))
    }
    let notes = await bed.state.notes
    #expect(notes.count == SyncState.noteLimit)
    #expect(notes.first == .storeFailed(Fix.relayA, events: 0, error: "failure 11"))
    #expect(notes.last == .storeFailed(Fix.relayA, events: 0, error: "failure \(total)"))
  }

  /// A completed range is taken into the machine's coverage only once the store wrote it: when the write fails, it is
  /// noted and nothing counts as covered.
  @Test func aCoverageWriteThatFailsCoversNothing() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 2)])
    try await bed.store.database.write { db in
      try db.execute(
        sql: "CREATE TEMP TRIGGER refuse_coverage BEFORE INSERT ON coverage BEGIN SELECT RAISE(FAIL, 'refused'); END")
    }
    await bed.discoverAndStart()
    let state = await bed.state
    #expect(state.notes.contains { if case .coverageStoreFailed = $0 { true } else { false } })
    let coverage = try #require(await bed.sync.machine?.coverage)
    #expect(coverage.ranges.isEmpty, "\(coverage.ranges)")
  }

  // MARK: - Routes that cannot serve

  @Test func aRelayThatCannotServeIsListedAndPlannedAgainWhenUsable() async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayB: { $0.authRequiredForReads = true }])
    await bed.discoverAndStart()
    var state = await bed.state
    #expect(state.relays[Fix.relayB]?.cannotServe != nil)
    #expect(state.plan?.unrouted[.cannotServe] == [Fix.authors[1].publicKey])
    #expect(state.plan?.relays.contains(Fix.relayB) == false)
    bed.network.state.withLock { $0.relays[Fix.relayB]?.config.authRequiredForReads = false }
    await bed.sync.routeUsable(Fix.relayB)
    await bed.settle()
    state = await bed.state
    #expect(state.plan?.relays.contains(Fix.relayB) == true)
    #expect(state.plan?.unrouted.isEmpty == true)
    #expect(state.relays[Fix.relayB]?.liveSince != nil)
  }

  /// The pool's AUTH outcomes are fed as `routeUsable`: the relay authenticated, or the user allowed AUTH there (M3
  /// brings the signer; here the outcomes are the pool's output).
  @Test(arguments: [false, true])
  func anAuthOutcomeMakesARouteUsableAgain(allowed: Bool) async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayB: { $0.authRequiredForReads = true }])
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays.contains(Fix.relayB) == false)
    bed.network.state.withLock { $0.relays[Fix.relayB]?.config.authRequiredForReads = false }
    let key = SessionKey(relay: Fix.relayB, account: Fix.account.publicKey)
    await bed.sync.enqueue(.pool([allowed ? .authAnswerRemembered(key, .allow) : .authenticated(key)]))
    await bed.settle()
    let state = await bed.state
    #expect(state.plan?.relays.contains(Fix.relayB) == true)
    #expect(state.relays[Fix.relayB]?.cannotServe == nil)
  }

  @Test func aDeniedAnswerChangesNothing() async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayB: { $0.authRequiredForReads = true }])
    await bed.discoverAndStart()
    let key = SessionKey(relay: Fix.relayB, account: Fix.account.publicKey)
    await bed.sync.enqueue(.pool([.authAnswerRemembered(key, .deny)]))
    await bed.settle()
    #expect(await bed.state.plan?.relays.contains(Fix.relayB) == false)
  }

  // MARK: - Per-group results

  @Test func resumeResultsAreKeptPerGroup() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 30)])
    // Author 3 also routes through relay A, and is covered there up to 100 s ago: two resume groups.
    let extra = Fix.relayList(Fix.authors[3], write: [Fix.relayA])
    bed.network.state.withLock { $0.relays[Fix.bootA]?.store([extra]) }
    let shape = Filter(authors: [Fix.authors[3].publicKey], kinds: SyncConfig().kinds).shape
    try bed.store.recordFilterShape(shape, relay: Fix.relayA, account: Fix.account.publicKey)
    try bed.store.recordCompleted(
      CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 3600, until: Fix.now - 100),
      account: Fix.account.publicKey)
    await bed.discoverAndStart()
    let results = try #require(await bed.state.relays[Fix.relayA]?.resumeResults)
    #expect(results.count == 2, "\(results)")
    #expect(results.contains(.complete))
    #expect(results.contains { if case .gap = $0 { true } else { false } })
  }

  /// When every group of a relay's resume ends inside one input (an AUTH question is open there, so each stalls at
  /// once), every group's result is kept, not only the last.
  @Test func resumeResultsAreKeptPerGroupWhenEveryGroupEndsAtOnce() async throws {
    let bed = try SyncWorld.make()
    // Author 3 also routes through relay A.
    let extra = Fix.relayList(Fix.authors[3], write: [Fix.relayA])
    bed.network.state.withLock { $0.relays[Fix.bootA]?.store([extra]) }
    await bed.discoverAndStart()
    #expect(await bed.state.relays[Fix.relayA]?.resumeResults == [.complete])
    // Author 3 is covered 50 s further than author 0 on relay A: the next resume has two groups.
    let resumedAt = bed.unixNow
    await bed.advance(by: .seconds(100))
    let shape = Filter(authors: [Fix.authors[3].publicKey], kinds: SyncConfig().kinds).shape
    await bed.sync.enqueue(
      .sync(
        .coverageRecorded(CoverageInterval(relay: Fix.relayA, shape: shape, since: resumedAt, until: resumedAt + 50))))
    let status = try #require(await bed.sync.machine?.statuses[Fix.relayA])
    var asking = status
    asking.authQuestionOpen = true
    await bed.sync.enqueue(.sync(.relayStatus(Fix.relayA, asking)))
    await bed.sync.resume()
    let results = try #require(await bed.state.relays[Fix.relayA]?.resumeResults)
    #expect(results == [.incomplete(.stalled(.auth)), .incomplete(.stalled(.auth))], "\(results)")
  }

  // MARK: - Session limits

  @Test func theSocketCapAndBudgetComeFromTheSettingsAndDiscoveryFinishesPastThem() async throws {
    var settings = Fix.settings
    settings.socketCap = 1
    settings.limitsRelays = true
    settings.outboxBudget = 3
    settings.mobileDataBudget = 2
    #expect(Sync.sessionLimits(settings, isMobile: false) == SessionLimits(socketCap: 1, relayBudget: 3))
    settings.mobileData = true
    #expect(Sync.sessionLimits(settings, isMobile: true) == SessionLimits(socketCap: 1, relayBudget: 2))
    settings.mobileData = false
    let bed = try SyncWorld.make(settings: settings)
    await bed.sync.discover()
    await bed.settle()
    let state = await bed.state
    #expect(state.discovery.phase == .finished)
    #expect(state.relays[Fix.bootB]?.sessionRefused == true)
  }

  /// At the relay budget, a replan that drops a relay (it asks for AUTH on reads) and picks a replacement closes the
  /// dropped relay's session first, so the pool admits the replacement's.
  @Test func aReplanAtTheBudgetClosesTheDroppedRelayBeforeOpeningItsReplacement() async throws {
    let bed = try SyncWorld.twoRelays(budget: 2, authOnA: true, notes: Fix.notes(Fix.authors[0], count: 2))
    await bed.discoverAndStart()
    let state = await bed.state
    #expect(state.plan?.relays == [Fix.own, Fix.relayB])
    let relays = await bed.sync.pool.sessionKeys.map(\.relay)
    #expect(Set(relays) == [Fix.own, Fix.relayB], "the dropped relay's session closed, the replacement's opened")
    #expect(state.relays[Fix.relayB]?.sessionRefused == false)
    #expect(state.relays[Fix.relayB]?.liveSince != nil)
    #expect(state.relays[Fix.relayB]?.resumeResults == [.complete])
  }
}

/// A lifecycle source that records the order of its calls and delivers changes posted by the test.
final class RecordingLifecycleSource: ApplicationLifecycleSource, Sendable {
  private struct State {
    var calls: [String] = []
    var continuation: AsyncStream<LifecycleChange>.Continuation?
    var buffered: [LifecycleChange] = []
  }

  private let state = Mutex(State())
  private let snapshotValue: LifecycleSnapshot

  init(snapshot: LifecycleSnapshot) {
    snapshotValue = snapshot
  }

  var calls: [String] { state.withLock { $0.calls } }

  func post(_ change: LifecycleChange) {
    let continuation = state.withLock { state -> AsyncStream<LifecycleChange>.Continuation? in
      if state.continuation == nil { state.buffered.append(change) }
      return state.continuation
    }
    continuation?.yield(change)
  }

  func subscribe() -> LifecycleSubscription {
    let (stream, continuation) = AsyncStream.makeStream(of: LifecycleChange.self)
    let buffered = state.withLock { state in
      state.calls.append("subscribe")
      state.continuation = continuation
      defer { state.buffered = [] }
      return state.buffered
    }
    for change in buffered { continuation.yield(change) }
    let snapshot = snapshotValue
    return LifecycleSubscription(changes: stream) { [self] in
      state.withLock { $0.calls.append("snapshot") }
      return snapshot
    }
  }
}
