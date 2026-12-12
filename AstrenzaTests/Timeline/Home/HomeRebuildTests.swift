import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Sync
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// A newer discovery result with other follows rebuilds Home's timeline in place (decision 0002, M2b-L): the shown
/// list stays until the new one is ready, the new one is built while the shown list is at rest and restored where the
/// post being read was, and the frame-stepped container keeps that post within 1 pt across the swap and through the
/// late resolves and top inserts that follow. The `dropsRestoreOnRebuild` mutant must fail.
@MainActor @Suite(.serialized, .hangCap)
struct HomeRebuildTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "rebuild-alice")
  let bob = TestSigner(label: "rebuild-bob")
  let carol = TestSigner(label: "rebuild-carol")

  /// A post of `words` words: rows of several heights.
  private func note(_ signer: TestSigner, _ second: Int64, words: Int = 8) -> Event {
    let text = (0..<words).map { "word\($0 + 1)" }.joined(separator: " ")
    return signer.sign(createdAt: second, kind: 1, content: "note \(second): \(text)")
  }

  private func profile(_ signer: TestSigner, _ second: Int64, _ name: String) -> Event {
    signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
  }

  /// Sixty posts of alice and bob, 100 s apart, and twenty of carol between them (followed only after the swap).
  private func stored() -> [Event] {
    let shown = (1...60).map { index in
      note(index % 2 == 0 ? alice : bob, Int64(index) * 100, words: 6 + (index * 7) % 40)
    }
    let joining = (1...20).map { index in note(carol, Int64(index) * 300 + 50, words: 10 + index % 5 * 9) }
    return shown + joining
  }

  /// A session whose home sync started from a stored result, with alice and bob as its authors.
  private func homeSession() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start(snapshot: true)
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey, bob.publicKey])
    await sync.publish(AccountSessionLaunchTests.fromSnapshot)
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (session, sync)
  }

  /// The background discovery's result added carol: the session asks for another timeline.
  private func swap(_ session: AccountSession, _ sync: FakeSync) async {
    await sync.setAuthors([alice.publicKey, bob.publicKey, carol.publicKey])
    await sync.publish {
      $0.discovery.background = nil
      $0.discovery.source = .discovery
      $0.discovery.changes += 1
      $0.discovery.followsChanges += 1
    }
    await eventually { session.homeStarts == 2 }
  }

  /// Runs the model as Home's task does (`.task(id: homeStarts)`), until a source other than `previous` shows.
  private func running(_ model: HomeTimelineModel, after previous: HomeTimelineSource? = nil) async -> (
    Task<Void, Never>, HomeTimelineSource?
  ) {
    let task = Task { await model.run() }
    await eventually { model.source.map { $0 !== previous } ?? false }
    return (task, model.source)
  }

  @Test func theShownTimelineStaysUntilTheRebuiltOneIsRestored() async throws {
    let store = RecordingStore(stored())
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (first, started) = await running(model)
    let shown = try #require(started)
    shown.tick(now: 1)
    let read = note(alice, 3_000, words: 6 + (30 * 7) % 40)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    let saved = try #require(shown.savedPosition)
    await swap(session, sync)
    // The store's reads wait: the new run is building, and the shown list stays.
    let readsBefore = store.reads.count
    store.setHolding(true)
    defer { store.setHolding(false) }
    first.cancel()
    let second = Task { await model.run() }
    defer { second.cancel() }
    await eventually { store.reads.count > readsBefore }
    #expect(model.source === shown, "the shown timeline left before the new one was ready")
    store.setHolding(false)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(
      rebuilt.pendingRestore?.rowID == HomeTimelineSource.rowID(saved.post),
      "the rebuilt timeline is not restored where it was read")
    rebuilt.tick(now: 2)
    #expect(rebuilt.rowIDs.contains(HomeTimelineSource.rowID(note(carol, 3_050, words: 10 + 10 % 5 * 9).id)))
    #expect(await sync.count("startHome") == 1)
  }

  /// A list that moves (a finger on it, a momentum) or a pull that spins is not replaced: the rebuild waits until it
  /// rests.
  @Test func theRebuildWaitsUntilTheShownListRests() async throws {
    backend.timelineStore = RecordingStore(stored())
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    var frames = 0
    model.nextFrame = {
      frames += 1
      await Task.yield()
    }
    let (first, started) = await running(model)
    let shown = try #require(started)
    shown.tick(now: 1)
    let hold = FakeHold()
    hold.decelerating = true
    shown.growthHold = hold
    await swap(session, sync)
    first.cancel()
    let second = Task { await model.run() }
    defer { second.cancel() }
    await eventually { frames > 3 }
    #expect(model.source === shown, "a decelerating list was replaced")
    hold.decelerating = false
    hold.tracking = true
    let waited = frames
    await eventually { frames > waited + 3 }
    #expect(model.source === shown, "a list under a finger was replaced")
    hold.tracking = false
    await eventually { model.source !== shown }
  }

  /// The list moved while the rebuild read its first page: the page is read again from the position the list rests at
  /// now, so the restored post is the one read last.
  @Test func aListThatMovedDuringTheRebuildIsReadAgain() async throws {
    let store = RecordingStore(stored())
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (first, started) = await running(model)
    let shown = try #require(started)
    shown.tick(now: 1)
    let before = note(alice, 3_000, words: 6 + (30 * 7) % 40)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(before.id), offset: 0)
    await swap(session, sync)
    let readsBefore = store.reads.count
    store.setHolding(true)
    defer { store.setHolding(false) }
    first.cancel()
    let second = Task { await model.run() }
    defer { second.cancel() }
    await eventually { store.reads.count > readsBefore }
    let after = note(alice, 2_000, words: 6 + (20 * 7) % 40)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(after.id), offset: -30)
    store.setHolding(false)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(rebuilt.pendingRestore?.rowID == HomeTimelineSource.rowID(after.id))
    #expect(rebuilt.pendingRestore?.offset == -30)
  }

  // MARK: - The swap in the container

  /// The deviation, in points, of the post being read from where it was before the swap: right after the rebuilt
  /// list shows, and through the late resolves and top inserts after it. `mutant`: the rebuild drops the restore.
  private func swapDeviation(mutant: Bool, listFirst: Bool) async throws -> (CGFloat, [SimulationViolation]) {
    let store = RecordingStore(stored())
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    model.dropsRestoreOnRebuild = mutant
    model.nextFrame = { await Task.yield() }
    let (first, started) = await running(model)
    let shown = try #require(started)
    let old = ContainerSimulation(home: shown)
    old.idle(2)
    for _ in 0..<40 { old.step(scroll: 40) }
    old.idle(5)
    // Late resolves (a profile changes what rows draw) and a top insert on the shown list before the swap.
    await eventually { await sync.storedSubscriberCount == 1 }
    let bobsName = profile(bob, 10, "Bob")
    let top = note(alice, 9_000, words: 30)
    store.add([bobsName, top])
    await sync.store([bobsName, top])
    await eventually {
      old.step()
      return shown.materializer.post(top.id) != nil && shown.index(of: HomeTimelineSource.rowID(top.id)) != nil
    }
    old.idle(5)
    let anchor = try #require(shown.readingAnchor)
    let read = anchor.rowID
    let before = try #require(old.offset(of: read))
    #expect(old.violations.isEmpty, "\(old.violations)")
    await swap(session, sync)
    first.cancel()
    let (second, rebuiltSource) = await running(model, after: shown)
    defer { second.cancel() }
    let rebuilt = try #require(rebuiltSource)
    // Home's list is keyed by its source: the rebuilt source gets a new list.
    old.tearDown()
    let sim = ContainerSimulation(home: rebuilt, listFirst: listFirst)
    defer { sim.tearDown() }
    sim.idle(2)
    var deviation = abs((sim.offset(of: read) ?? .infinity) - before)
    sim.begin("after the swap", pinning: read)
    // Late resolves (carol's profile) and top inserts after the swap.
    await eventually { await sync.storedSubscriberCount >= 2 }
    let carolsName = profile(carol, 10, "Carol")
    let newer = [note(carol, 9_100, words: 40), note(bob, 9_200, words: 12)]
    store.add([carolsName] + newer)
    await sync.store([carolsName] + newer)
    await eventually {
      sim.step()
      return newer.allSatisfy { rebuilt.index(of: HomeTimelineSource.rowID($0.id)) != nil }
    }
    sim.idle(10)
    deviation = max(deviation, abs((sim.offset(of: read) ?? .infinity) - before))
    return (deviation, sim.violations)
  }

  @Test(arguments: [false, true])
  func aSwapKeepsThePostBeingReadInPlace(listFirst: Bool) async throws {
    let (deviation, violations) = try await swapDeviation(mutant: false, listFirst: listFirst)
    #expect(deviation <= ContainerSimulation.threshold, "the post being read moved \(deviation) pt across the swap")
    #expect(violations.isEmpty, "\(violations)")
  }

  /// The mutant drops the rebuild's restore: the rebuilt list starts at its top, and the check catches it.
  @Test func aRebuildWithoutTheRestoreFails() async throws {
    let (deviation, _) = try await swapDeviation(mutant: true, listFirst: false)
    #expect(deviation > ContainerSimulation.threshold, "the mutant kept the post in place: the check proves nothing")
  }
}
