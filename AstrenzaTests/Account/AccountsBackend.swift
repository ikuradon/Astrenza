import AccountKeys
import Foundation
import NostrKit
import RelayCore
import RelayPool
import RemoteSigner
import Store
import StoreCore
import Sync
import SyncCore

@testable import Astrenza
@testable import TimelineSources

/// A sync whose discovery finishes at once, with one author to read. As a sender's it has something to send until it is
/// stopped.
actor ListedSync: AccountSync {
  private let account: PublicKey
  private let backend: AccountsBackend
  private var subscribers: [AsyncStream<SyncState>.Continuation] = []
  private var state = SyncState()
  private var sending: CheckedContinuation<Void, Never>?
  private var isStopped = false

  init(account: PublicKey, backend: AccountsBackend) { (self.account, self.backend) = (account, backend) }

  func launch() { discover() }
  func discover() {
    state.discovery.phase = .finished
    state.discovery.account = FixtureData.summary(account)
    for subscriber in subscribers { subscriber.yield(state) }
  }

  func sendOutbox() async {
    await backend.sends(account)
    if !isStopped { await withCheckedContinuation { sending = $0 } }
  }

  func stop() async {
    guard !isStopped else { return }
    isStopped = true
    await backend.stops(account)
    sending?.resume()
  }

  func publish(_ event: NostrKit.Event) async { await backend.publishes(event) }
  func writeRelays() -> [RelayURL] { [FakeSync.pageRelay] }

  func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport? {
    guard let policy = await policy() else { return nil }
    return await backend.cleans(account, by: policy)
  }

  /// The relays say nothing of the follow list.
  func newest(_ record: AccountRecord) async -> NewestRecord {
    await backend.asksForFollows(account)
    return .unknown(silent: [])
  }

  func startHome(discoversLater: Bool) {}
  func pull() -> AsyncStream<RelayAnswers> { AsyncStream { $0.finish() } }
  func markStored() -> Int { 0 }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) -> GapFillResult { GapFillResult(stops: [], gaps: []) }
  func homeAuthors() async -> [PublicKey]? { [backend.author] }
  func lookUpProfiles(_ authors: [PublicKey], for place: IndexLookups.Place) -> ProfileLookupResult {
    ProfileLookupResult()
  }
  func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> { AsyncStream { $0.finish() } }
  func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) -> [ClosedRange<Int64>] { [] }
  func storedEventsCountingMarks() -> StoredEvents { StoredEvents(events: AsyncStream { _ in }, marksBefore: 0) }
  func setNetworkPath(_ status: NetworkPathStatus) {}
  func setMobileData(_ on: Bool, picturesWait: Bool, settles: Bool) {}
  func states() -> AsyncStream<SyncState> {
    let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self)
    continuation.yield(state)
    subscribers.append(continuation)
    return stream
  }
  func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }
}

/// `FakeBackend` for several accounts: each has its own place, and what its syncs do is noted, in order.
@MainActor
final class AccountsBackend: AccountBackend {
  enum Event {
    case made
    case sends
    case stopped
  }

  let base = FakeBackend()
  let author: PublicKey
  private(set) var events: [PublicKey: [Event]] = [:]
  /// The accounts a sync was made for before the last one had stopped.
  private(set) var doubled: Set<PublicKey> = []
  /// Whose syncs stop only once `releaseStops()` lets them.
  var holdsStops: PublicKey?
  private(set) var heldStops: [CheckedContinuation<Void, Never>] = []
  /// The question for a follow list that waits until `releaseFollows()`.
  private(set) var heldFollows: CheckedContinuation<Void, Never>?
  private var running: Set<PublicKey> = []
  /// What the accounts' syncs were given to send.
  private(set) var published: [NostrKit.Event] = []
  private var positions: [PublicKey: MemoryHomePosition] = [:]
  /// What the accounts keep, as the storage page counts and cleans it.
  var stores: [PublicKey: GRDBStore] = [:]
  var storageLimits = StorageLimits()
  /// Called after each step of a clean-up a sync makes.
  var stepped: () -> Void = {}

  init(author: PublicKey) { self.author = author }

  func storage(of account: PublicKey) throws -> AccountStorage {
    guard let store = stores[account] else { throw AccountNotListed() }
    return AccountStorage(store: store)
  }

  func cleans(_ account: PublicKey, by policy: RetentionPolicy) -> RetentionReport? {
    defer { stepped() }
    return try? stores[account]?.evict(policy)
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    if !running.insert(account).inserted { doubled.insert(account) }
    events[account, default: []].append(.made)
    return ListedSync(account: account, backend: self)
  }

  func publishes(_ event: NostrKit.Event) { published.append(event) }

  func sends(_ account: PublicKey) { events[account, default: []].append(.sends) }

  func stops(_ account: PublicKey) async {
    if holdsStops == account { await withCheckedContinuation { heldStops.append($0) } }
    running.remove(account)
    events[account, default: []].append(.stopped)
  }

  func releaseStops() {
    holdsStops = nil
    for waiter in heldStops { waiter.resume() }
    heldStops = []
  }

  func asksForFollows(_ account: PublicKey) async { await withCheckedContinuation { heldFollows = $0 } }

  func releaseFollows() {
    heldFollows?.resume()
    heldFollows = nil
  }

  func positionStore(for account: PublicKey) throws -> any HomePositionStore {
    let store = positions[account] ?? MemoryHomePosition()
    positions[account] = store
    return store
  }

  var currentAccount: PublicKey? {
    get { base.currentAccount }
    set { base.currentAccount = newValue }
  }
  var accounts: [PublicKey] { base.accounts }
  func reorder(_ accounts: [PublicKey]) { base.reorder(accounts) }
  var preferences: any PreferenceStore { base.preferences }
  var keys: any AccountKeyStore { base.keys }
  var connections: any SignerConnectionStore { base.connections }
  var signerEnvironment: SignerEnvironment { base.signerEnvironment }
  var zaps: ZapParts { base.zaps }
  func records(for account: PublicKey) throws -> any AccountRecords { try base.records(for: account) }
  var mediaServers: MediaServerParts { base.mediaServers }
  var lifecycle: any ApplicationLifecycleSource { base.lifecycle }
  func entry(for account: PublicKey) async -> AccountListEntry { await base.entry(for: account) }
  func removeAccount(_ account: PublicKey) throws(AccountKeyError) { try base.removeAccount(account) }
  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey { try await base.resolve(entry) }
  func settings(for account: PublicKey) -> SyncSettings { base.settings(for: account) }
  func save(_ settings: SyncSettings, for account: PublicKey) throws { try base.save(settings, for: account) }
  /// The posts of accounts that do not have those of the others.
  var timelineStores: [PublicKey: any EventStore & Sendable] = [:]
  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable {
    timelineStores[account] ?? base.timelineStore
  }
  func discardUnconfirmed(_ account: PublicKey) { base.discardUnconfirmed(account) }
  func drafts(for account: PublicKey) throws -> any ComposerDrafts { try base.drafts(for: account) }
  var draftKeepers: DraftKeepers { base.draftKeepers }
  func mutes(for account: PublicKey) throws -> any DeviceMutes { try base.mutes(for: account) }
  func timelines(for account: PublicKey) throws -> any UserTimelineStore { base.userTimelines }
  func pictures(for account: PublicKey) throws -> PostPictures { try base.pictures(for: account) }
  func mentionMarks(for account: PublicKey) throws -> any MentionMarkStore { try base.mentionMarks(for: account) }
  func networkPaths() -> AsyncStream<NetworkPathStatus> { base.networkPaths() }
}
