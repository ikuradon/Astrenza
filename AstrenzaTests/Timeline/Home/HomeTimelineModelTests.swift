import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import Synchronization
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A store over `InMemoryStore` that records, for each read, the filter and whether it ran on the main thread, and can
/// be made to fail.
final class RecordingStore: EventStore, Sendable {
  struct Read: Sendable {
    let filter: Filter
    let onMain: Bool
  }

  private let base: Mutex<InMemoryStore>
  private let recorded = Mutex<[Read]>([])
  private let failing = Mutex(false)
  private let holding = Mutex<(@Sendable (Filter) -> Bool)?>(nil)
  private let released = NSCondition()

  init(_ events: [Event]) {
    var store = InMemoryStore()
    _ = store.insert(events.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    base = Mutex(store)
  }

  var reads: [Read] { recorded.withLock { $0 } }

  func add(_ events: [Event]) {
    base.withLock { _ = $0.insert(events.compactMap(VerifiedEvent.init(verifying:)), from: nil) }
  }

  func setFailing(_ fail: Bool) { failing.withLock { $0 = fail } }

  /// While set, every read waits (off the main thread: the feed's reads) until it is unset. There is no deadline, so a
  /// test that holds also unsets it in a `defer`.
  func setHolding(_ hold: Bool) {
    if hold {
      setHolding { _ in true }
    } else {
      setHolding(where: nil)
    }
  }

  /// While set, every read whose filter it matches waits.
  func setHolding(where held: (@Sendable (Filter) -> Bool)?) {
    released.lock()
    holding.withLock { $0 = held }
    released.broadcast()
    released.unlock()
  }

  func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }

  func events(matching filter: Filter) throws -> [Event] {
    recorded.withLock { $0.append(Read(filter: filter, onMain: Thread.isMainThread)) }
    released.lock()
    while holding.withLock({ $0?(filter) ?? false }) { released.wait() }
    released.unlock()
    if failing.withLock({ $0 }) { throw CocoaError(.fileReadUnknown) }
    return base.withLock { $0.events(matching: filter) }
  }

  func event(id: EventID) throws -> Event? { base.withLock { $0.event(id: id) } }

  func relays(seen id: EventID) throws -> Set<RelayURL> { [] }
}

/// The Home tab's timeline on the session's sync (decision 0002, M2b-6b): the store reads run off the main actor, each
/// batch carries its stored context, pull-to-refresh spins until the sync's resume ends, a store that cannot be read
/// is said, and a restarted sync gets its own timeline.
/// The task a pull's refresh action runs in.
@MainActor
final class PullTask {
  private(set) var id: Int?

  /// Wraps the source's refresh action so that it records the task it runs in.
  func record(_ source: HomeTimelineSource) {
    guard let refresh = source.refreshAction else { return }
    source.refreshAction = { [self] in
      id = currentTaskID()
      await refresh()
    }
  }
}

@MainActor @Suite(.hangCap)
struct HomeTimelineModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "model-alice")
  let bob = TestSigner(label: "model-bob")

  private func note(_ signer: TestSigner, _ second: Int64) -> Event {
    signer.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

  private func profile(_ signer: TestSigner, _ second: Int64, _ name: String) -> Event {
    signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
  }

  /// A session whose home sync started, with alice and bob as its authors.
  private func homeSession() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey, bob.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (session, sync)
  }

  /// Runs the model as Home's task does, until its source (another than `previous`) shows the first page.
  private func running(_ model: HomeTimelineModel, after previous: HomeTimelineSource? = nil) async -> (
    Task<Void, Never>, HomeTimelineSource?
  ) {
    let task = Task { await model.run() }
    await eventually { model.source.map { $0 !== previous } ?? false }
    guard let source = model.source else { return (task, nil) }
    source.tick(now: 1)
    return (task, source)
  }

  private func ids(_ source: HomeTimelineSource) -> [TimelineRowID] { source.rowIDs }

  @Test func theStoreReadsRunOffTheMainActor() async throws {
    let store = RecordingStore([note(alice, 100), note(bob, 200), profile(bob, 10, "Bob")])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    #expect(ids(source) == [note(bob, 200), note(alice, 100)].map { HomeTimelineSource.rowID($0.id) })
    let later = note(alice, 300)
    store.add([later])
    await eventually { await sync.storedSubscriberCount == 1 }
    await sync.store([later])
    await eventually {
      source.tick(now: 2)
      return source.index(of: HomeTimelineSource.rowID(later.id)) != nil
    }
    #expect(store.reads.count >= 3)
    #expect(store.reads.allSatisfy { !$0.onMain }, "a store read ran on the main thread")
  }

  /// A batch carries the stored profile of its author, read once: a later batch of the same author reads no profile.
  @Test func aBatchGetsItsStoredContextOnce() async throws {
    let store = RecordingStore([note(alice, 100), profile(bob, 10, "Bob")])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually { await sync.storedSubscriberCount == 1 }
    let first = note(bob, 200)
    await sync.store([first])
    await eventually { source.materializer.post(first.id) != nil }
    #expect(source.materializer.post(first.id)?.profile?.name == "Bob")
    let profileReads = store.reads.filter { $0.filter.kinds == [0] }.count
    let second = note(bob, 300)
    await sync.store([second])
    await eventually { source.materializer.post(second.id) != nil }
    #expect(store.reads.filter { $0.filter.kinds == [0] }.count == profileReads)
    #expect(source.materializer.post(second.id)?.profile?.name == "Bob")
  }

  @Test func pullToRefreshSpinsUntilTheSyncsResumeEnds() async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await sync.setHoldRefreshes(true)
    let pull = PullTask()
    pull.record(source)
    source.refresh()
    #expect(source.isRefreshing)
    // The pull's own task now waits in the held resume, or the pull ended without waiting for it.
    await eventually { await sync.heldRefreshCallers.contains(pull.id ?? 0) || !source.isRefreshing }
    #expect(source.isRefreshing, "the control stopped spinning while the resume ran")
    await sync.finishRefresh()
    await eventually { !source.isRefreshing }
  }

  /// UX-3: the gaps the sync knows show with the first page; a gap row's tap runs the sync's gap fill, and the row is
  /// tappable again once the fill (and what it stored) ended; a gap the sync no longer reports leaves.
  @Test func aGapRowsTapRunsTheSyncsGapFill() async throws {
    backend.timelineStore = RecordingStore([note(alice, 1_000), note(bob, 100)])
    let (session, sync) = try await homeSession()
    await sync.publish { $0.gaps = [200...900] }
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    let gap = HomeGap.rowID(lowerBound: 200)
    let load = { () -> HomeGap.Load? in
      guard case .homeGap(let shown) = source.row(gap)?.content else { return nil }
      return shown.load
    }
    #expect(
      ids(source) == [
        HomeTimelineSource.rowID(note(alice, 1_000).id), gap, HomeTimelineSource.rowID(note(bob, 100).id),
      ])
    source.loadGap(gap)
    source.tick(now: 2)
    #expect(load() == .loading)
    await eventually { await sync.count("fillGap") == 1 }
    await eventually {
      source.tick(now: 3)
      return load() == .idle
    }
    await sync.publish { $0.gaps = [] }
    await eventually {
      source.tick(now: 4)
      return source.index(of: gap) == nil
    }
  }

  /// A refresh whose posts come in two batches, newer first (two relays answer apart): the older post lands between
  /// the newer one and the shown top, a late insert that waits on screen (R11). The refresh ends only once both
  /// batches reached the source, though the last one's context read ends after the sync's refresh returned, and it
  /// ends then although the older post waits: that post stays waiting, counted.
  @Test func aRefreshEndsOnceTheBatchesItStoredReachedTheSource() async throws {
    let store = RecordingStore([note(alice, 100)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    await eventually { await sync.storedSubscriberCount == 1 }
    await sync.setHoldRefreshes(true)
    source.refresh()
    // The pull's request to show what waits: nothing waits yet.
    source.tick(now: 2)
    await eventually { await sync.heldRefreshCount == 1 }
    let newer = note(bob, 300)
    let older = note(alice, 200)
    await sync.store([newer])
    await eventually { source.materializer.post(newer.id) != nil }
    store.setHolding(true)
    defer { store.setHolding(false) }
    await sync.store([older])
    await sync.finishRefresh()
    // The resume returned: the refresh now waits for its mark, behind the held batch, or it already ended.
    await eventually { model.marks?.waitingCount == 1 || !source.isRefreshing }
    #expect(source.isRefreshing, "the refresh ended before its last batch reached the source")
    #expect(source.materializer.post(older.id) == nil)
    store.setHolding(false)
    await eventually { !source.isRefreshing }
    #expect(source.materializer.post(older.id) != nil, "the refresh ended before its last batch reached the source")
    source.tick(now: 3)
    #expect(source.index(of: HomeTimelineSource.rowID(newer.id)) != nil)
    #expect(source.waitingLateCount == 1, "the older post did not wait on screen")
  }

  /// A pull while a restart's new sync waits for its discovery: the shown feed still lists the stopped sync, so the
  /// pull refreshes that one, whose mark this feed reads, and ends (the new sync's mark would never reach it).
  @Test func aPullWhileARestartWaitsForDiscoveryEnds() async throws {
    let (session, first) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually { await first.storedSubscriberCount == 1 }
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(second !== first)
    #expect(session.homeStarts == 1)
    source.refresh()
    #expect(source.isRefreshing)
    await eventually { !source.isRefreshing }
    #expect(await first.count("refresh") == 1)
  }

  /// A run cancelled while it reads a batch's context ends after the next run started: it ends only its own feed, so
  /// a pull in the next run still spins until the batch its refresh stored reached that run's source.
  @Test func aCancelledRunDoesNotEndTheNextRunsFeed() async throws {
    let store = RecordingStore([note(alice, 100)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (firstTask, firstSource) = await running(model)
    await eventually { await sync.storedSubscriberCount == 1 }
    let bobKey = bob.publicKey
    let bobsProfile: @Sendable (Filter) -> Bool = { $0.kinds == [0] && $0.authors?.contains(bobKey) == true }
    // The first run reads the context of bob's post (his profile) when it is cancelled.
    store.setHolding(where: bobsProfile)
    defer { store.setHolding(false) }
    await sync.store([note(bob, 200)])
    await eventually { store.reads.contains { bobsProfile($0.filter) } }
    firstTask.cancel()
    let (secondTask, secondSource) = await running(model, after: firstSource)
    defer { secondTask.cancel() }
    let source = try #require(secondSource)
    await eventually { await sync.storedSubscriberCount == 2 }
    // The first run's read ends, and that run with it, while the second runs.
    store.setHolding(false)
    await firstTask.value
    await sync.setHoldRefreshes(true)
    source.refresh()
    await eventually { await sync.heldRefreshCount == 1 }
    let later = note(bob, 300)
    store.setHolding(where: bobsProfile)
    await sync.store([later])
    await eventually { store.reads.filter { bobsProfile($0.filter) }.count == 2 }
    await sync.finishRefresh()
    // The resume returned: the refresh now waits for its mark, behind the held batch, or it already ended.
    await eventually { model.marks?.waitingCount == 1 || !source.isRefreshing }
    #expect(source.isRefreshing, "the refresh ended before its batch reached the source")
    store.setHolding(false)
    await eventually { !source.isRefreshing }
    #expect(source.materializer.post(later.id) != nil, "the refresh ended before its batch reached the source")
  }

  @Test func aStoreThatCannotBeOpenedIsSaid() async throws {
    backend.failTimelineStore = true
    let (session, _) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    await model.run()
    #expect(model.source == nil)
    #expect(model.problem == HomeTimelineModel.readProblem)
  }

  /// A batch whose context cannot be read still shows, and Home says the store could not be read.
  @Test func aBatchWhoseContextCannotBeReadShowsAndIsSaid() async throws {
    let store = RecordingStore([note(alice, 100)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    #expect(model.problem == nil)
    store.setFailing(true)
    await eventually { await sync.storedSubscriberCount == 1 }
    let later = note(bob, 200)
    await sync.store([later])
    await eventually { source.materializer.post(later.id) != nil }
    #expect(model.problem == HomeTimelineModel.readProblem)
  }

  /// A restart starts another home sync: the timeline run for it reads that sync's batches.
  @Test func aRestartedSyncGetsItsOwnTimeline() async throws {
    let (session, first) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (firstTask, firstSource) = await running(model)
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(second !== first)
    await second.setAuthors([alice.publicKey, bob.publicKey])
    await second.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    firstTask.cancel()
    await firstTask.value
    let (secondTask, secondSource) = await running(model, after: firstSource)
    defer { secondTask.cancel() }
    let source = try #require(secondSource)
    #expect(source !== firstSource)
    await eventually { await second.storedSubscriberCount == 1 }
    let later = note(alice, 300)
    await second.store([later])
    await eventually { source.materializer.post(later.id) != nil }
  }
}
