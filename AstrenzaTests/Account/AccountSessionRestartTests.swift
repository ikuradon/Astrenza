import AccountKeys
import NostrKit
import RelayCore
import RelayPool
import RemoteSigner
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A sync whose first `stop()` calls wait until the test releases them, so a restart can be caught in mid-stop.
actor GatedSync: AccountSync {
  private(set) var calls: [String] = []
  private var gateArmed: Bool
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var holding = 0

  init(gated: Bool) { gateArmed = gated }

  func discover() { calls.append("discover") }
  func launch() { calls.append("launch") }
  func startHome(discoversLater: Bool) { calls.append("startHome") }
  func pull() -> AsyncStream<RelayAnswers> { AsyncStream { $0.finish() } }
  func markStored() -> Int { 0 }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) -> GapFillResult { GapFillResult(stops: [], gaps: []) }
  func homeAuthors() -> [PublicKey]? { nil }
  func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) -> ProfileLookupResult {
    ProfileLookupResult()
  }
  func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> { AsyncStream { $0.finish() } }
  func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) -> [ClosedRange<Int64>] { [] }
  func storedEventsCountingMarks() -> StoredEvents { StoredEvents(events: AsyncStream { _ in }, marksBefore: 0) }

  func stop() async {
    calls.append("stop")
    if gateArmed {
      holding += 1
      await withCheckedContinuation { waiters.append($0) }
    }
  }

  func release() {
    gateArmed = false
    for waiter in waiters { waiter.resume() }
    waiters = []
  }

  func setNetworkPath(_ status: NetworkPathStatus) {}
  func setMobileData(_ on: Bool, picturesWait: Bool, settles: Bool) {}
  func states() -> AsyncStream<SyncState> { AsyncStream { $0.yield(SyncState()) } }
  func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }
  func count(_ call: String) -> Int { calls.filter { $0 == call }.count }
}

/// Makes a gated sync first, then ungated ones.
@MainActor
final class GatedBackend: AccountBackend {
  var currentAccount: PublicKey?
  let accounts: [PublicKey] = []
  let preferences: any PreferenceStore = MemoryPreferences()
  private(set) var syncs: [GatedSync] = []
  let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
  let keys: any AccountKeyStore = InMemoryAccountKeyStore()
  let connections: any SignerConnectionStore = InMemorySignerConnectionStore()
  let signerEnvironment = FixtureSigner().environment
  let zaps = FixtureZaps().parts
  let mediaServers = MediaServerParts.unreachable
  func records(for account: PublicKey) throws -> any AccountRecords { MemoryAccountRecords() }

  func entry(for account: PublicKey) async -> AccountListEntry { AccountListEntry(account: account) }
  func removeAccount(_ account: PublicKey) {}
  func reorder(_ accounts: [PublicKey]) {}
  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey { FixtureData.account }
  func settings(for account: PublicKey) -> SyncSettings { SyncSettings() }
  func save(_ settings: SyncSettings, for account: PublicKey) throws {}

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    let sync = GatedSync(gated: syncs.isEmpty)
    syncs.append(sync)
    return sync
  }

  func drafts(for account: PublicKey) throws -> any ComposerDrafts { MemoryComposerDrafts() }
  let draftKeepers = DraftKeepers()
  func mutes(for account: PublicKey) throws -> any DeviceMutes { MemoryDeviceMutes() }
  func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore { MemoryMentionMarks() }
  func discardUnconfirmed(_ account: PublicKey) {}
  func networkPaths() -> AsyncStream<NetworkPathStatus> { AsyncStream { _ in } }
  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable { InMemoryStore() }
  func positionStore(for account: PublicKey) throws -> any HomePositionStore { MemoryHomePosition() }
  func timelines(for account: PublicKey) throws -> any UserTimelineStore { MemoryUserTimelines() }
}

@MainActor @Suite(.hangCap)
struct AccountSessionRestartTests {
  let backend = GatedBackend()

  /// `stop()` arrives while a restart waits for the old sync to stop: no replacement may be left running.
  @Test func aStopDuringARestartLeavesNoSyncRunning() async throws {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    var settings = session.settings
    settings.outboxBudget = 12
    let restart = Task { try await session.apply(settings) }
    let first = backend.syncs[0]
    await eventually { await first.holding == 1 }
    let stopping = Task { await session.stop() }
    await eventually { await first.holding == 2 }
    await first.release()
    await stopping.value
    try await restart.value
    for (index, sync) in backend.syncs.enumerated() {
      #expect(await sync.count("stop") >= 1, "sync #\(index) is still running after the session stopped")
    }
  }

  /// Two saves in a row while the first restart waits: the first replacement must not be dropped unstopped.
  @Test func twoRestartsLeaveOnlyTheLastSyncRunning() async throws {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    var one = session.settings
    one.outboxBudget = 12
    var two = one
    two.outboxBudget = 14
    let firstRestart = Task { try await session.apply(one) }
    let first = backend.syncs[0]
    await eventually { await first.holding == 1 }
    let secondRestart = Task { try await session.apply(two) }
    await eventually { await first.holding == 2 }
    await first.release()
    try await firstRestart.value
    try await secondRestart.value
    var running = 0
    for sync in backend.syncs where await sync.count("stop") == 0 { running += 1 }
    #expect(running == 1, "\(running) syncs are running; only the last one should be")
    #expect(session.settings.outboxBudget == 14)
  }
}

@MainActor @Suite(.hangCap)
struct AccountSessionReplacementTests {
  let backend = FakeBackend()

  func started() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    return (session, try #require(backend.lastSync))
  }

  @Test func aRestartedSyncGetsTheLastPath() async throws {
    let (session, first) = try await started()
    backend.send(.cellular)
    await eventually { await first.paths.count == 1 }
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(second !== first)
    #expect(await second.linkCalls == ["mobile data true", "path up"])
  }

  @Test func aSyncThatCannotBeMadeAgainIsShown() async throws {
    let (session, first) = try await started()
    backend.failMakingSync = true
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    #expect(await first.count("stop") == 1)
    #expect(session.syncProblem != nil)
    #expect(backend.syncs.count == 1)
  }
}
