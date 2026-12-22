import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Synchronization
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A position store whose saves can be held, logging when a save ended and when the position was read.
final class HeldHomePosition: HomePositionStore {
  private let base = MemoryHomePosition()
  private let holding = Mutex(false)
  private let released = NSCondition()
  private let logged = Mutex<[String]>([])

  var log: [String] { logged.withLock { $0 } }

  /// While set, a save waits (off the main thread: the feed's) until it is unset. There is no deadline, so a test that
  /// holds also unsets it in a `defer`.
  func setHolding(_ hold: Bool) {
    released.lock()
    holding.withLock { $0 = hold }
    released.broadcast()
    released.unlock()
  }

  func homePosition() throws -> HomeSavedPosition? {
    logged.withLock { $0.append("read") }
    return try base.homePosition()
  }

  func saveHomePosition(_ position: HomeSavedPosition) throws {
    logged.withLock { $0.append("saving") }
    released.lock()
    while holding.withLock({ $0 }) { released.wait() }
    released.unlock()
    try base.saveHomePosition(position)
    logged.withLock { $0.append("saved") }
  }
}

/// What a run of the Home timeline's model waits for: a request ends at its own refresh
/// mark, a run cancelled before it shows its source shows nothing, and a restarted run reads the position the run
/// before it saved. Another tab shown in between neither ends the run nor restarts the sync, and a restart while it shows
/// restores the position saved on leaving.
@MainActor @Suite(.hangCap)
struct HomeTimelineModelRequestTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "request-alice")
  let bob = TestSigner(label: "request-bob")

  private func note(_ signer: TestSigner, _ second: Int64) -> Event {
    signer.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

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

  private func running(_ model: HomeTimelineModel, after previous: HomeTimelineSource? = nil) async -> (
    Task<Void, Never>, HomeTimelineSource?
  ) {
    let task = Task { await model.run() }
    await eventually { model.source.map { $0 !== previous } ?? false }
    guard let source = model.source else { return (task, nil) }
    source.tick(now: 1)
    return (task, source)
  }

  /// The gap rows on screen the source reports reach the sync, every report in the order it was made, though the
  /// sync is an actor each report awaits on its own.
  @Test func theGapRowsOnScreenReachTheSyncInOrder() async throws {
    backend.timelineStore = RecordingStore([note(alice, 1_000), note(bob, 100)])
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    let reports: [[ClosedRange<Int64>]] = [[200...900], [], [200...900], [300...400, 600...700], []]
    for ranges in reports { source.gapsOnScreenChanged?(ranges) }
    await eventually { await sync.gapsOnScreen.count == reports.count }
    #expect(await sync.gapsOnScreen == reports)
  }

  /// A pull that ends while a gap load runs reads its own mark; the load still waits for its own, after the batch
  /// it stored, so the posts it brought reach the source before it ends.
  @Test func aRefreshMarkDoesNotEndAGapLoadsWait() async throws {
    let store = RecordingStore([note(alice, 1_000), note(bob, 100)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    await sync.publish { $0.gaps = [200...900] }
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually { await sync.storedSubscriberCount == 1 }
    let gap = HomeGap.rowID(lowerBound: 200)
    let load = { () -> HomeGap.Load? in
      guard case .homeGap(let shown) = source.row(gap)?.content else { return nil }
      return shown.load
    }
    await sync.setHoldFills(true)
    source.loadGap(gap)
    source.tick(now: 2)
    await eventually { await sync.heldFillCount == 1 }
    // A pull ends meanwhile: its mark is read.
    source.refresh()
    await eventually { !source.isRefreshing }
    // The fill stores a post, whose context read is slow, then ends.
    let loaded = note(bob, 500)
    store.setHolding(true)
    defer { store.setHolding(false) }
    await sync.store([loaded])
    await sync.finishFills()
    // The fill returned: the load now waits for its own mark, behind the held batch, or it already ended.
    await eventually { model.marks?.waitingCount == 1 || !source.finishingGapLoads.isEmpty }
    source.tick(now: 3)
    #expect(load() == .loading, "the load ended before the batch it stored reached the source")
    store.setHolding(false)
    await eventually {
      source.tick(now: 4)
      return load() == .idle
    }
    #expect(source.index(of: HomeTimelineSource.rowID(loaded.id)) != nil)
    #expect(source.waitingLateCount == 0, "the loaded post waited as a late insert")
  }

  /// A run cancelled while it waits for the sync's first state assigns no source.
  @Test func aRunCancelledWhileItWaitsForTheSyncsStateShowsNothing() async throws {
    backend.timelineStore = RecordingStore([note(alice, 1_000)])
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    await sync.setHoldNextStates(true)
    let task = Task { await model.run() }
    await eventually { await sync.heldStates == 1 }
    task.cancel()
    await task.value
    #expect(model.source == nil)
  }

  /// A restarted run reads its position only once the run before it saved where the reader was.
  @Test func aRestartedRunReadsThePositionTheRunBeforeSaved() async throws {
    let positions = HeldHomePosition()
    backend.positions = positions
    let read = note(bob, 200)
    backend.timelineStore = RecordingStore([note(alice, 300), read, note(alice, 100)])
    let (session, _) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (firstTask, firstSource) = await running(model)
    let first = try #require(firstSource)
    first.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    let saved = try #require(first.savedPosition)
    #expect(saved.post == read.id)
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    await second.setAuthors([alice.publicKey, bob.publicKey])
    await second.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    firstTask.cancel()
    await firstTask.value
    positions.setHolding(true)
    defer { positions.setHolding(false) }
    let reads = positions.log.filter { $0 == "read" }.count
    let secondTask = Task { await model.run() }
    defer { secondTask.cancel() }
    await eventually { positions.log.contains("saving") }
    // The new run waits for the save before it reads the position, or it read it already.
    await eventually { model.waitsForSave || positions.log.filter { $0 == "read" }.count > reads }
    #expect(positions.log.filter { $0 == "read" }.count == reads, "the position was read before it was saved")
    #expect(model.source === first, "the new run went on before the position was saved")
    positions.setHolding(false)
    await eventually { model.source.map { $0 !== first } ?? false }
    let log = positions.log
    #expect(log.filter { $0 == "read" }.count == reads + 1)
    #expect(Array(log.suffix(2)) == ["saved", "read"], "the new run read the position before it was saved: \(log)")
    #expect(try positions.homePosition() == saved)
  }

  /// Only a launch without a saved position opens at the newest post; the next one comes back to the post read.
  @Test func onlyAFirstLaunchOpensAtTheNewestPost() async throws {
    let positions = MemoryHomePosition()
    backend.positions = positions
    let read = note(bob, 200)
    backend.timelineStore = RecordingStore([note(alice, 300), read, note(alice, 100)])
    let (session, _) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    model.appeared()
    let (task, shown) = await running(model)
    let first = try #require(shown)
    #expect(first.opensAtNewest)
    first.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    let saved = try #require(first.savedPosition)
    model.disappeared()
    await eventually { (try? positions.homePosition()) == saved }
    task.cancel()
    await task.value
    let (relaunched, second) = await running(HomeTimelineModel(session: session))
    defer { relaunched.cancel() }
    #expect(try #require(second).opensAtNewest == false)
    #expect(second?.pendingRestore == first.readingAnchor)
  }

  /// A position that cannot be read may exist: the launch does not follow, which would mark everything read.
  @Test func aLaunchWhosePositionCannotBeReadIsNoFirstLaunch() async throws {
    struct Unreadable: HomePositionStore {
      func homePosition() throws -> HomeSavedPosition? { throw CancellationError() }
      func saveHomePosition(_ position: HomeSavedPosition) throws {}
    }
    backend.positions = Unreadable()
    backend.timelineStore = RecordingStore([note(alice, 300)])
    let (session, _) = try await homeSession()
    let (task, shown) = await running(HomeTimelineModel(session: session))
    defer { task.cancel() }
    #expect(try #require(shown).opensAtNewest == false)
  }

  /// While Home stays on screen the reading position is saved at every step it changed in, and only then.
  @Test func theReadingPositionIsSavedWhileHomeStaysOnScreen() async throws {
    let positions = HeldHomePosition()
    backend.positions = positions
    let read = note(bob, 200)
    backend.timelineStore = RecordingStore([note(alice, 300), read, note(alice, 100)])
    let (session, _) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, shown) = await running(model)
    defer { task.cancel() }
    let source = try #require(shown)
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    var steps = 0
    await model.savePositionWhileShown {
      steps += 1
      if steps > 3 { throw CancellationError() }
    }
    await eventually { positions.log.contains("saved") }
    #expect(try positions.homePosition() == source.savedPosition)
    #expect(positions.log.filter { $0 == "saving" }.count == 1, "an unchanged position was written again")
  }

  /// Another tab shown and Home shown again: the timeline keeps its source, so the list and its reading position stay,
  /// and the sync is neither restarted nor asked to start again. Leaving saves the reading position.
  @Test func leavingHomeForAnotherTabKeepsTheTimelineAndTheSync() async throws {
    let read = note(alice, 100)
    let store = RecordingStore([read, note(bob, 200)])
    backend.timelineStore = store
    let positions = MemoryHomePosition()
    backend.positions = positions
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    model.appeared()
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    let saved = try #require(source.savedPosition)
    model.disappeared()
    await eventually { (try? positions.homePosition()) == saved }
    model.appeared()
    #expect(model.source === source)
    #expect(session.homeStarts == 1)
    #expect(backend.syncs.count == 1)
    #expect(await sync.count("discover") == 1)
    #expect(await sync.count("startHome") == 1)
    #expect(await sync.count("stop") == 0)
    let later = note(alice, 300)
    store.add([later])
    await eventually { await sync.storedSubscriberCount == 1 }
    await sync.store([later])
    await eventually { source.materializer.post(later.id) != nil }
  }

  /// Settings saved while another tab shows restart the sync: the new run builds its source while Home is hidden, from
  /// the position saved when Home was left, and Home shows that source when it comes back. Nothing overwrites the saved
  /// position meanwhile.
  @Test func aRestartWhileHomeIsHiddenRestoresThePositionSavedOnLeaving() async throws {
    let read = note(bob, 200)
    backend.timelineStore = RecordingStore([note(alice, 300), read, note(alice, 100)])
    let positions = MemoryHomePosition()
    backend.positions = positions
    let (session, _) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    model.appeared()
    let (firstTask, firstSource) = await running(model)
    let first = try #require(firstSource)
    let anchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    first.readingAnchor = anchor
    let saved = try #require(first.savedPosition)
    model.disappeared()
    await eventually { (try? positions.homePosition()) == saved }
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    await second.setAuthors([alice.publicKey, bob.publicKey])
    await second.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    firstTask.cancel()
    await firstTask.value
    let (secondTask, secondSource) = await running(model, after: first)
    defer { secondTask.cancel() }
    let source = try #require(secondSource)
    #expect(source.pendingRestore == anchor)
    model.appeared()
    #expect(model.source === source)
    #expect(source.pendingRestore == anchor)
    #expect(try positions.homePosition() == saved)
  }
}
