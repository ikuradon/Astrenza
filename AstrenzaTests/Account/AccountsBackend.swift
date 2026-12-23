import AccountKeys
import Foundation
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Sync
import SyncCore
import Synchronization

@testable import Astrenza
@testable import TimelineSources

/// What the syncs and the outbox senders of several accounts did, in order.
final class AccountsLog: Sendable {
  enum Event: Equatable {
    case opened
    case stopped
    case sends
    case sent
  }

  private let events = Mutex<[(account: PublicKey, event: Event)]>([])

  func add(_ event: Event, _ account: PublicKey) { events.withLock { $0.append((account, event)) } }

  func events(of account: PublicKey) -> [Event] {
    events.withLock { $0.filter { $0.account == account }.map(\.event) }
  }

  /// The accounts for which something began before what ran for it had stopped.
  var doubled: Set<PublicKey> {
    events.withLock { events in
      var (running, doubled) = (Set<PublicKey>(), Set<PublicKey>())
      for (account, event) in events {
        switch event {
        case .opened, .sends: if !running.insert(account).inserted { doubled.insert(account) }
        case .stopped, .sent: running.remove(account)
        }
      }
      return doubled
    }
  }
}

/// A sync whose discovery finishes at once, with one author to read.
actor ListedSync: AccountSync {
  private let account: PublicKey
  private let author: PublicKey
  private let log: AccountsLog
  private var subscribers: [AsyncStream<SyncState>.Continuation] = []
  private var state = SyncState()

  init(account: PublicKey, author: PublicKey, log: AccountsLog) {
    (self.account, self.author, self.log) = (account, author, log)
    log.add(.opened, account)
  }

  func launch() { discover() }
  func discover() {
    state.discovery.phase = .finished
    state.discovery.account = FixtureData.summary(account)
    for subscriber in subscribers { subscriber.yield(state) }
  }

  func startHome() {}
  func refresh() -> Int { 0 }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) -> GapFillResult { GapFillResult(stops: [], gaps: []) }
  func homeAuthors() -> [PublicKey]? { [author] }
  func lookUpProfiles(_ authors: [PublicKey]) -> Set<PublicKey> { [] }
  func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> { AsyncStream { $0.finish() } }
  func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) -> [ClosedRange<Int64>] { [] }
  func storedEventsCountingMarks() -> StoredEvents { StoredEvents(events: AsyncStream { _ in }, marksBefore: 0) }
  func stop() { log.add(.stopped, account) }
  func setNetworkPath(_ status: NetworkPathStatus) {}
  func setMobileData(_ on: Bool) {}
  func states() -> AsyncStream<SyncState> {
    let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self)
    continuation.yield(state)
    subscribers.append(continuation)
    return stream
  }
  func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }
}

/// Sends until it is stopped, and its `stop()` can be made to wait.
@MainActor
final class ListedSender: OutboxSending {
  private let account: PublicKey
  private let log: AccountsLog
  private var isStopped = false
  private var running: CheckedContinuation<Void, Never>?
  private var stopping: [CheckedContinuation<Void, Never>] = []
  var holdsStop = false
  var heldStops: Int { stopping.count }

  init(account: PublicKey, log: AccountsLog) {
    (self.account, self.log) = (account, log)
    log.add(.sends, account)
  }

  func run() async {
    if !isStopped { await withCheckedContinuation { running = $0 } }
  }

  func stop() async {
    if holdsStop { await withCheckedContinuation { stopping.append($0) } }
    guard !isStopped else { return }
    isStopped = true
    log.add(.sent, account)
    running?.resume()
  }

  func releaseStops() {
    holdsStop = false
    for waiter in stopping { waiter.resume() }
    stopping = []
  }
}

/// `FakeBackend` for several accounts: each has its own place, and its syncs and senders are logged.
@MainActor
final class AccountsBackend: AccountBackend {
  let base = FakeBackend()
  let log = AccountsLog()
  let author: PublicKey
  private(set) var senders: [PublicKey: ListedSender] = [:]
  private var positions: [PublicKey: MemoryHomePosition] = [:]

  init(author: PublicKey) { self.author = author }

  func makeSender(_ account: PublicKey) -> ListedSender {
    let sender = ListedSender(account: account, log: log)
    senders[account] = sender
    return sender
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    ListedSync(account: account, author: author, log: log)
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
  var keys: any AccountKeyStore { base.keys }
  var lifecycle: any ApplicationLifecycleSource { base.lifecycle }
  func entry(for account: PublicKey) async -> AccountListEntry { await base.entry(for: account) }
  func removeAccount(_ account: PublicKey) throws(AccountKeyError) { try base.removeAccount(account) }
  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey { try await base.resolve(entry) }
  func settings(for account: PublicKey) -> SyncSettings { base.settings(for: account) }
  func save(_ settings: SyncSettings, for account: PublicKey) throws { try base.save(settings, for: account) }
  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable { base.timelineStore }
  func discardUnconfirmed(_ account: PublicKey) { base.discardUnconfirmed(account) }
  func drafts(for account: PublicKey) throws -> any ComposerDrafts { try base.drafts(for: account) }
  func mutes(for account: PublicKey) throws -> any DeviceMutes { try base.mutes(for: account) }
  func networkPaths() -> AsyncStream<NetworkPathStatus> { base.networkPaths() }
}
