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
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellRecoveryTests {
  typealias Fix = SyncFixtures

  // MARK: - Retention

  @Test func retentionRunsOnlyAfterPagingEndsAndSweepsInItsSlot() async throws {
    let store = try GRDBStore()
    let stranger = TestSigner(label: "shell-stranger")
    let old = stranger.sign(createdAt: Fix.now - 30 * 86_400, kind: 1, content: "old")
    let superseded = stranger.sign(createdAt: Fix.now - 20, kind: 0, content: "{}")
    let newer = stranger.sign(createdAt: Fix.now - 10, kind: 0, content: "{}")
    for event in [old, superseded, newer] {
      _ = try store.ingest([event], from: Fix.relayB)
    }
    #expect(try store.relays(seen: superseded.id) == [Fix.relayB])
    var bed = try SyncWorld.make(configure: [Fix.relayA: { $0.neverAnswer = true }])
    bed = try SyncTestBed(
      account: Fix.account.publicKey, relays: bed.network.state.withLock { Array($0.relays.values) },
      nip05: bed.nip05.answers.withLock { $0 }, store: store)
    await bed.discoverAndStart()
    #expect(await bed.sync.machine?.ranges.isEmpty == false, "relay A's resume pages")
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 7 * 86_400, accounts: [Fix.account.publicKey]))
    await bed.settle()
    #expect(try store.event(id: old.id) != nil, "retention waits while a range pages")
    #expect(!(await bed.state.notes.contains { if case .retention = $0 { true } else { false } }))
    await bed.advance(by: .seconds(31))
    #expect(await bed.sync.machine?.ranges.isEmpty == true)
    #expect(try store.event(id: old.id) == nil, "evicted once paging ended")
    #expect(try store.relays(seen: superseded.id).isEmpty, "the sweep ran in the slot")
    #expect(try store.relays(seen: newer.id) == [Fix.relayB])
    #expect(await bed.state.notes.contains(.retention(evicted: 1, shrunkCoverage: 0, sweptRelayRecords: 1)))
  }

  @Test func anUndecodableCoverageShapeIsListedInTheNotes() async throws {
    let bed = try SyncWorld.make()
    let stranger = TestSigner(label: "shell-stranger")
    _ = try bed.store.ingest([stranger.sign(createdAt: Fix.now - 30 * 86_400, kind: 1, content: "old")], from: nil)
    try await bed.store.database.write { db in
      try db.execute(
        sql: "INSERT INTO coverage (account, relay, shape, since, until) VALUES (?, ?, 'not a shape', 0, 10)",
        arguments: [Fix.account.publicKey.hex, Fix.relayA.string])
    }
    await bed.discoverAndStart()
    await bed.sync.requestRetention(RetentionPolicy(before: Fix.now - 86_400, accounts: [Fix.account.publicKey]))
    await bed.settle()
    #expect(await bed.state.notes.contains(.undecodableCoverageShape("not a shape")))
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
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA], kinds: [1, 6])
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
      from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayA, Fix.relayB], kinds: [1, 6])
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
    let shape = Filter(authors: [Fix.authors[3].publicKey], kinds: [1, 6]).shape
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

  // MARK: - Session limits

  @Test func theSocketCapAndBudgetComeFromTheSettingsAndDiscoveryFinishesPastThem() async throws {
    var settings = Fix.settings
    settings.socketCap = 1
    settings.outboxBudget = 1
    settings.mobileDataBudget = 1
    #expect(Sync.sessionLimits(settings) == SessionLimits(socketCap: 1, relayBudget: 1))
    settings.mobileData = true
    settings.mobileDataBudget = 1
    #expect(Sync.sessionLimits(settings).relayBudget == 1)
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
