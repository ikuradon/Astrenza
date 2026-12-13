import Foundation
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza

/// A sync that records what it was asked and publishes the states a test gives it.
actor FakeSync: AccountSync {
  private(set) var calls: [String] = []
  private(set) var mobileData: [Bool] = []
  private(set) var paths: [NetworkPathStatus] = []
  /// Mobile data and path calls in the order they came.
  private(set) var linkCalls: [String] = []
  private var state = SyncState()
  private var stateSubscribers: [Int: StateSubscriber] = [:]
  private var lastStateSubscriber = 0
  private var settleWaiters: [CheckedContinuation<Void, Never>] = []
  private var storedSubscribers: [AsyncStream<[Event]>.Continuation] = []
  /// Refresh marks sent (empty batches): the number of the last one.
  private(set) var marks = 0
  /// What `homeAuthors()` answers.
  var authors: [PublicKey]?
  /// When set, each refresh waits for `finishRefresh()`.
  var holdRefreshes = false
  private var heldRefreshes: [CheckedContinuation<Void, Never>] = []
  var heldRefreshCount: Int { heldRefreshes.count }
  /// The tasks (`currentTaskID()`) that called each refresh held so far.
  private(set) var heldRefreshCallers: [Int] = []
  /// When set, each gap fill waits for `finishFills()` before it marks its end.
  var holdFills = false
  private var heldFills: [CheckedContinuation<Void, Never>] = []
  var heldFillCount: Int { heldFills.count }
  /// When set, the next `states()` stream lists nothing until the sync publishes (`heldStates` counts them).
  var holdNextStates = false
  private(set) var heldStates = 0

  func discover() { calls.append("discover") }
  func launch() { calls.append("launch") }
  func startHome() { calls.append("startHome") }

  /// As the sync's: once the resume ended, an empty batch marks the end of what it stored; returns its number.
  func refresh() async -> Int {
    calls.append("refresh")
    if holdRefreshes {
      heldRefreshCallers.append(currentTaskID())
      await withCheckedContinuation { heldRefreshes.append($0) }
    }
    store([])
    return marks
  }

  /// The gap rows on screen the app reported, in order.
  private(set) var gapsOnScreen: [[ClosedRange<Int64>]] = []

  func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) { gapsOnScreen.append(ranges) }

  /// As the sync's: the fill ends at once, with the gaps it holds, after marking the end of what it stored.
  func fillGap(_ range: ClosedRange<Int64>) async -> GapFillResult {
    calls.append("fillGap")
    if holdFills { await withCheckedContinuation { heldFills.append($0) } }
    store([])
    return GapFillResult(stops: [], gaps: state.gaps, mark: marks)
  }

  func finishRefresh() {
    for waiter in heldRefreshes { waiter.resume() }
    heldRefreshes = []
  }

  func finishFills() {
    for waiter in heldFills { waiter.resume() }
    heldFills = []
  }

  func setHoldFills(_ hold: Bool) { holdFills = hold }
  func setHoldNextStates(_ hold: Bool) { holdNextStates = hold }

  func setAuthors(_ authors: [PublicKey]?) { self.authors = authors }
  func setHoldRefreshes(_ hold: Bool) { holdRefreshes = hold }
  func homeAuthors() -> [PublicKey]? { authors }
  func lookUpProfiles(_ authors: [PublicKey]) -> Set<PublicKey> { [] }

  /// What the next `fetchAuthorPage` calls answer, in order (none left: a page no relay answered); each page's events
  /// reach the stored-events subscribers before it returns, as the sync's do. A held page waits for
  /// `finishAuthorPages()` before it stores and returns.
  var authorPages: [(events: [Event], result: AuthorPages.Result)] = []
  private(set) var authorPageCalls: [(author: PublicKey, until: Int64?)] = []
  var holdAuthorPages = false
  private var heldAuthorPages: [CheckedContinuation<Void, Never>] = []
  var heldAuthorPageCount: Int { heldAuthorPages.count }

  func fetchAuthorPage(_ author: PublicKey, until: Int64?) async -> AuthorPages.Result {
    authorPageCalls.append((author, until))
    if holdAuthorPages { await withCheckedContinuation { heldAuthorPages.append($0) } }
    guard !authorPages.isEmpty else { return AuthorPages.Result(asked: [Self.pageRelay]) }
    let page = authorPages.removeFirst()
    if !page.events.isEmpty { store(page.events) }
    return page.result
  }

  /// The final results `authorPageRest` gives, by page number (none: `nil`); each one's events reach the stored-events
  /// subscribers before it returns. A held one waits for `finishAuthorPageRests()`.
  var authorPageRests: [Int: (events: [Event], result: AuthorPages.Result)] = [:]
  private(set) var authorPageRestCalls: [Int] = []
  var holdAuthorPageRests = false
  private var heldAuthorPageRests: [CheckedContinuation<Void, Never>] = []

  func authorPageRest(_ fetch: Int) async -> AuthorPages.Result? {
    authorPageRestCalls.append(fetch)
    if holdAuthorPageRests { await withCheckedContinuation { heldAuthorPageRests.append($0) } }
    guard let rest = authorPageRests.removeValue(forKey: fetch) else { return nil }
    if !rest.events.isEmpty { store(rest.events) }
    return rest.result
  }

  func setAuthorPageRests(_ rests: [Int: (events: [Event], result: AuthorPages.Result)], hold: Bool) {
    (authorPageRests, holdAuthorPageRests) = (rests, hold)
  }

  func finishAuthorPageRests() {
    holdAuthorPageRests = false
    for waiter in heldAuthorPageRests { waiter.resume() }
    heldAuthorPageRests = []
  }

  func setAuthorPages(_ pages: [(events: [Event], result: AuthorPages.Result)]) { authorPages = pages }
  func setHoldAuthorPages(_ hold: Bool) { holdAuthorPages = hold }

  func finishAuthorPages() {
    for waiter in heldAuthorPages { waiter.resume() }
    heldAuthorPages = []
  }

  static let pageRelay = RelayURL("wss://relay.example.com")

  func storedEventsCountingMarks() -> StoredEvents {
    let (stream, continuation) = AsyncStream.makeStream(of: [Event].self)
    storedSubscribers.append(continuation)
    return StoredEvents(events: stream, marksBefore: marks)
  }

  /// Hands a batch to every stored-events subscriber, as the store would after inserting it (an empty one is the next
  /// refresh mark).
  func store(_ events: [Event]) {
    if events.isEmpty { marks += 1 }
    for subscriber in storedSubscribers { subscriber.yield(events) }
  }

  var storedSubscriberCount: Int { storedSubscribers.count }
  func stop() { calls.append("stop") }
  func setNetworkPath(_ status: NetworkPathStatus) {
    paths.append(status)
    linkCalls.append("path \(status.available ? "up" : "down")")
  }

  func setMobileData(_ on: Bool) {
    mobileData.append(on)
    linkCalls.append("mobile data \(on)")
  }

  /// Like the sync's stream, it keeps only the newest state a consumer has not taken. It also knows how far each
  /// consumer got: a `for await` loop asks for the next state only after its body finished with the one before, so
  /// `statesSettled()` can wait until every state sent was dealt with, instead of waiting for some time.
  func states() -> AsyncStream<SyncState> {
    lastStateSubscriber += 1
    let id = lastStateSubscriber
    var subscriber = StateSubscriber()
    if holdNextStates {
      holdNextStates = false
      heldStates += 1
    } else {
      subscriber.pending = state
    }
    stateSubscribers[id] = subscriber
    // A consumer that drops the stream without ending it (a loop that returns) never asks again.
    let dropped = Dropped { Task { await self.endStateSubscriber(id) } }
    return AsyncStream {
      withExtendedLifetime(dropped) {}
      return await withTaskCancellationHandler {
        await self.nextState(for: id)
      } onCancel: {
        Task { await self.endStateSubscriber(id) }
      }
    }
  }

  /// Returns once every `states()` consumer took the last state published and asks for the next one, or ended: what
  /// the states published so far can change has changed.
  func statesSettled() async {
    guard !statesAreSettled else { return }
    await withCheckedContinuation { settleWaiters.append($0) }
  }

  private var statesAreSettled: Bool {
    stateSubscribers.values.allSatisfy { $0.ended || $0.waiter != nil }
  }

  private func nextState(for id: Int) async -> SyncState? {
    guard let subscriber = stateSubscribers[id], !subscriber.ended, !Task.isCancelled else {
      endStateSubscriber(id)
      return nil
    }
    if let pending = subscriber.pending {
      stateSubscribers[id]?.pending = nil
      return pending
    }
    return await withCheckedContinuation { continuation in
      stateSubscribers[id]?.waiter = continuation
      resumeSettleWaiters()
    }
  }

  private func endStateSubscriber(_ id: Int) {
    guard let subscriber = stateSubscribers[id], !subscriber.ended else { return }
    stateSubscribers[id] = StateSubscriber(ended: true)
    subscriber.waiter?.resume(returning: nil)
    resumeSettleWaiters()
  }

  private func resumeSettleWaiters() {
    guard statesAreSettled else { return }
    let waiters = settleWaiters
    settleWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> {
    calls.append("followLifecycle")
    return Task {}
  }

  func publish(_ change: @Sendable (inout SyncState) -> Void) {
    change(&state)
    for id in stateSubscribers.keys.sorted() {
      guard let subscriber = stateSubscribers[id], !subscriber.ended else { continue }
      if let waiter = subscriber.waiter {
        stateSubscribers[id]?.waiter = nil
        waiter.resume(returning: state)
      } else {
        stateSubscribers[id]?.pending = state
      }
    }
  }

  /// Discovery finished with the fixture's account summary.
  func finishDiscovery(account: PublicKey = FixtureData.account) {
    publish {
      $0.discovery.phase = .finished
      $0.discovery.account = FixtureData.summary(account)
    }
  }

  func count(_ call: String) -> Int { calls.filter { $0 == call }.count }
}

/// A `states()` consumer: the newest state it has not taken, and its request for the next one while it waits.
private struct StateSubscriber {
  var pending: SyncState?
  var waiter: CheckedContinuation<SyncState?, Never>?
  var ended = false
}

/// Runs `action` when the stream that holds it is released.
private final class Dropped: Sendable {
  let action: @Sendable () -> Void

  init(_ action: @escaping @Sendable () -> Void) { self.action = action }

  deinit { action() }
}

struct FakeNIP05: NIP05Resolving {
  var answer: Result<PublicKey, NIP05LookupError> = .success(FixtureData.account)

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    switch answer {
    case .success(let key): NIP05Resolution(address: address, publicKey: key, relays: [])
    case .failure(let error): throw error
    }
  }
}

/// Accounts in memory: the syncs it made, the settings saved, and a network path stream the test feeds.
@MainActor
final class FakeBackend: AccountBackend {
  var currentAccount: PublicKey?
  var nip05 = FakeNIP05()
  var saved: [PublicKey: SyncSettings] = [:]
  var failSaving = false
  var failMakingSync = false
  private(set) var syncs: [FakeSync] = []
  private(set) var discarded: [PublicKey] = []
  /// The store the Home timeline reads (`timelineStore(for:)`).
  var timelineStore: any EventStore & Sendable = InMemoryStore()
  var failTimelineStore = false
  /// Where the Home timeline keeps its reading position (`positionStore(for:)`).
  var positions: any HomePositionStore = MemoryHomePosition()
  /// "make" for each sync asked for and "discard" for each store discarded, in order.
  private(set) var events: [String] = []
  let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
  private var pathContinuations: [AsyncStream<NetworkPathStatus>.Continuation] = []
  /// When set, each lookup takes the NIP-05 answer of the moment it began, then waits for `releaseLookup()`.
  var holdLookups = false
  private var heldLookups: [CheckedContinuation<Void, Never>] = []
  var heldLookupCount: Int { heldLookups.count }

  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
    let answer = nip05
    if holdLookups { await withCheckedContinuation { heldLookups.append($0) } }
    return try await AccountEntry.resolve(entry, nip05: answer).0
  }

  /// Lets the oldest held lookup answer.
  func releaseLookup() {
    guard !heldLookups.isEmpty else { return }
    heldLookups.removeFirst().resume()
  }

  func settings(for account: PublicKey) -> SyncSettings { saved[account] ?? SyncSettings() }

  func save(_ settings: SyncSettings, for account: PublicKey) throws {
    if failSaving { throw CocoaError(.fileWriteUnknown) }
    saved[account] = settings
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    events.append("make")
    if failMakingSync { throw CocoaError(.fileReadUnknown) }
    let sync = FakeSync()
    syncs.append(sync)
    return sync
  }

  func discardUnconfirmed(_ account: PublicKey) {
    events.append("discard")
    discarded.append(account)
  }

  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable {
    if failTimelineStore { throw CocoaError(.fileReadUnknown) }
    return timelineStore
  }

  func positionStore(for account: PublicKey) throws -> any HomePositionStore { positions }

  func networkPaths() -> AsyncStream<NetworkPathStatus> {
    let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathStatus.self)
    pathContinuations.append(continuation)
    return stream
  }

  func send(_ path: NetworkPathStatus) {
    for continuation in pathContinuations { continuation.yield(path) }
  }

  var lastSync: FakeSync? { syncs.last }
}

/// Waits until the condition holds, checking it again each time the other ready tasks had their turn (the models hop
/// through tasks on the main actor and the fakes' actors). It has no deadline, so how fast the machine runs decides
/// nothing; a condition that never holds runs into the suite's `hangCap`. Only for a condition that, once it holds,
/// keeps holding until the test acts again.
@MainActor
func eventually(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  while !(await condition()) {
    if Task.isCancelled {
      Issue.record("the test was stopped before the condition held", sourceLocation: sourceLocation)
      return
    }
    await Task.yield()
  }
}

/// Names the task that runs the caller, the same across actor hops. A task-local value would not do: a `Task {}` made
/// inside the task inherits it, so a call from that other task would look like the caller's own.
func currentTaskID() -> Int {
  withUnsafeCurrentTask { $0?.hashValue } ?? 0
}

extension Trait where Self == TimeLimitTrait {
  /// Stops a test that hangs (a wait whose condition never holds); it never decides a result that ends.
  static var hangCap: Self { .timeLimit(.minutes(1)) }
}

extension NetworkPathStatus {
  static let wifi = NetworkPathStatus(available: true, interfaces: ["wifi"])
  static let cellular = NetworkPathStatus(available: true, interfaces: ["cellular"], isExpensive: true)
  static let lowData = NetworkPathStatus(available: true, interfaces: ["wifi"], isConstrained: true)
}
