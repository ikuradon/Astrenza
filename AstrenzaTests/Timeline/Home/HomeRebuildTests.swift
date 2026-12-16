import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Sync
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A newer discovery result with other follows rebuilds Home's timeline in place (decision 0002, "Launch from the
/// stored discovery snapshot"): the shown list stays until the new one is ready, the new one is built while the shown
/// list is at rest and restored where the post being read was, and the frame-stepped container keeps that post within
/// 1 pt across the swap and through the late resolves and top inserts that follow. While Home is on screen the rebuild
/// waits until Home leaves it or the next pull. The `dropsRestoreOnRebuild` and `rebuildsFollowsAtOnce` mutants must
/// fail.
@MainActor @Suite(.serialized, .hangCap)
struct HomeRebuildTests {
  let world = HomeRebuildWorld()
  var backend: FakeBackend { world.backend }

  /// The model is not shown (Home never appeared): a swap rebuilds at once, within the same run.
  @Test func theShownTimelineStaysUntilTheRebuiltOneIsRestored() async throws {
    let store = RecordingStore(world.stored())
    backend.timelineStore = store
    let (session, sync) = try await world.homeSession()
    let model = HomeTimelineModel(session: session)
    let (run, started) = await world.running(model)
    defer { run.cancel() }
    let shown = try #require(started)
    shown.tick(now: 1)
    let read = world.shownNote(30)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(read.id), offset: -12)
    let saved = try #require(shown.savedPosition)
    // The store's reads wait: the new timeline is building, and the shown list stays.
    let readsBefore = store.reads.count
    store.setHolding(true)
    defer { store.setHolding(false) }
    await world.swap(session, sync)
    await eventually { store.reads.count > readsBefore }
    #expect(model.source === shown, "the shown timeline left before the new one was ready")
    store.setHolding(false)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(
      rebuilt.pendingRestore?.rowID == HomeTimelineSource.rowID(saved.post),
      "the rebuilt timeline is not restored where it was read")
    rebuilt.tick(now: 2)
    #expect(rebuilt.rowIDs.contains(HomeTimelineSource.rowID(world.joiningNote(10).id)))
    #expect(await sync.count("startHome") == 1)
    #expect(model.builds == 2)
  }

  /// A list that moves (a finger on it, a momentum) or a pull that spins is not replaced: the rebuild waits until it
  /// rests.
  @Test func theRebuildWaitsUntilTheShownListRests() async throws {
    backend.timelineStore = RecordingStore(world.stored())
    let (session, sync) = try await world.homeSession()
    let model = HomeTimelineModel(session: session)
    var frames = 0
    model.nextFrame = {
      frames += 1
      await Task.yield()
    }
    let (run, started) = await world.running(model)
    defer { run.cancel() }
    let shown = try #require(started)
    shown.tick(now: 1)
    let hold = FakeHold()
    hold.decelerating = true
    shown.growthHold = hold
    await world.swap(session, sync)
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

  /// A second swap while the rebuild of the first waits for the list to rest: the rebuild reads the follows once the
  /// list rests, so the first list it shows has the newest ones (carol in, bob out), never the follows of the swap that
  /// woke it.
  @Test func theRebuildReadsTheFollowsOnceTheListRests() async throws {
    backend.timelineStore = RecordingStore(world.stored())
    let (session, sync) = try await world.homeSession()
    let model = HomeTimelineModel(session: session)
    var frames = 0
    model.nextFrame = {
      frames += 1
      await Task.yield()
    }
    let (run, started) = await world.running(model)
    defer { run.cancel() }
    let shown = try #require(started)
    shown.tick(now: 1)
    let hold = FakeHold()
    hold.decelerating = true
    shown.growthHold = hold
    var replacing: [HomeTimelineSource] = []
    model.sourceShown = { replacing.append($0) }
    await world.swap(session, sync)
    await eventually { frames > 3 }
    await world.swap(session, sync, to: [world.alice, world.carol])
    let waited = frames
    await eventually { frames > waited + 3 }
    #expect(replacing.isEmpty, "a moving list was replaced")
    hold.decelerating = false
    await eventually { !replacing.isEmpty }
    let first = replacing[0]
    first.tick(now: 2)
    #expect(first.rowIDs.contains(HomeTimelineSource.rowID(world.joiningNote(10).id)), "carol's posts are missing")
    #expect(
      !first.rowIDs.contains(HomeTimelineSource.rowID(world.shownNote(31).id)),
      "the first rebuilt list has the follows of the swap that woke the rebuild")
  }

  /// The list moved while the rebuild read its first page: the page is read again from the position the list rests at
  /// now, so the restored post is the one read last.
  @Test func aListThatMovedDuringTheRebuildIsReadAgain() async throws {
    let store = RecordingStore(world.stored())
    backend.timelineStore = store
    let (session, sync) = try await world.homeSession()
    let model = HomeTimelineModel(session: session)
    let (run, started) = await world.running(model)
    defer { run.cancel() }
    let shown = try #require(started)
    shown.tick(now: 1)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(world.shownNote(30).id), offset: 0)
    let readsBefore = store.reads.count
    store.setHolding(true)
    defer { store.setHolding(false) }
    await world.swap(session, sync)
    await eventually { store.reads.count > readsBefore }
    let after = world.shownNote(20)
    shown.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(after.id), offset: -30)
    store.setHolding(false)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    #expect(rebuilt.pendingRestore?.rowID == HomeTimelineSource.rowID(after.id))
    #expect(rebuilt.pendingRestore?.offset == -30)
  }

  // MARK: - The swap in the container

  /// Stores `events` and steps `sim` until `shown` shows the last of them.
  private func insert(_ events: [Event], into shown: HomeTimelineSource, _ sim: ContainerSimulation, _ sync: FakeSync)
    async throws
  {
    let store = try #require(backend.timelineStore as? RecordingStore)
    store.add(events)
    await sync.store(events)
    let last = try #require(events.last)
    await eventually {
      sim.step()
      return shown.index(of: HomeTimelineSource.rowID(last.id)) != nil
    }
  }

  /// The deviation, in points, of the post being read from where it was before the rebuild: right after the rebuilt
  /// list shows, and through the late resolves and top inserts after it; and the timelines built. `mutant`: the
  /// rebuild drops the restore. `trigger`: Home is on screen, and the swap waits for it (`nil`: Home is not shown, and
  /// the swap rebuilds at once).
  private func swapDeviation(
    mutant: Bool = false, listFirst: Bool = false, trigger: HomeRebuildTrigger? = nil
  ) async throws -> RebuildResult {
    backend.timelineStore = RecordingStore(world.stored())
    let (session, sync) = try await world.homeSession()
    let model = world.steppedModel(session)
    model.dropsRestoreOnRebuild = mutant
    if trigger != nil { model.appeared() }
    let (run, started) = await world.running(model)
    defer { run.cancel() }
    let shown = try #require(started)
    let old = ContainerSimulation(home: shown)
    old.idle(2)
    for _ in 0..<40 { old.step(scroll: 40) }
    old.idle(5)
    // Late resolves (a profile changes what rows draw) and a top insert on the shown list before the swap.
    await eventually { await sync.storedSubscriberCount == 1 }
    try await insert(
      [world.profile(world.bob, 10, "Bob"), world.note(world.alice, 9_000, words: 30)], into: shown, old, sync)
    old.idle(5)
    await world.swap(session, sync)
    if trigger != nil {
      // The swap waits while Home is shown, and the shown list goes on: another top insert reaches it.
      #expect(model.swapsTaken == 0 && model.source === shown, "the swap rebuilt Home under the reader")
      try await insert([world.note(world.bob, 9_050, words: 20)], into: shown, old, sync)
      old.idle(5)
    }
    let read = try #require(shown.readingAnchor).rowID
    let before = try #require(old.offset(of: read))
    #expect(old.violations.isEmpty, "\(old.violations)")
    trigger?.fire(on: model, shown: shown)
    await eventually { model.source !== shown }
    let rebuilt = try #require(model.source)
    // Home's list is keyed by its source: the rebuilt source gets a new list.
    old.tearDown()
    let sim = ContainerSimulation(home: rebuilt, listFirst: listFirst)
    defer { sim.tearDown() }
    sim.idle(2)
    var deviation = abs((sim.offset(of: read) ?? .infinity) - before)
    sim.begin("after the swap", pinning: read)
    // Late resolves (carol's profile) and top inserts after the swap.
    await eventually { await sync.storedSubscriberCount >= 2 }
    try await insert(
      [
        world.profile(world.carol, 10, "Carol"), world.note(world.carol, 9_100, words: 40),
        world.note(world.bob, 9_200, words: 12),
      ], into: rebuilt, sim, sync)
    sim.idle(10)
    deviation = max(deviation, abs((sim.offset(of: read) ?? .infinity) - before))
    return RebuildResult(deviation: deviation, violations: sim.violations, builds: model.builds)
  }

  @Test(arguments: [false, true])
  func aSwapKeepsThePostBeingReadInPlace(listFirst: Bool) async throws {
    let result = try await swapDeviation(listFirst: listFirst)
    #expect(
      result.deviation <= ContainerSimulation.threshold,
      "the post being read moved \(result.deviation) pt across the swap")
    #expect(result.violations.isEmpty, "\(result.violations)")
  }

  /// A swap while Home is on screen waits; leaving Home (another tab or a pushed screen), the background or a pull then
  /// rebuilds it once, and the post being read stays within 1 pt.
  @Test(arguments: HomeRebuildTrigger.allCases)
  func aSwapThatWaitedRebuildsOnceInPlace(trigger: HomeRebuildTrigger) async throws {
    let result = try await swapDeviation(trigger: trigger)
    #expect(
      result.deviation <= ContainerSimulation.threshold,
      "the post being read moved \(result.deviation) pt across the rebuild")
    #expect(result.violations.isEmpty, "\(result.violations)")
    #expect(result.builds == 2, "\(result.builds) timelines built")
  }

  /// The mutant drops the rebuild's restore: the rebuilt list starts at its top, and the check catches it.
  @Test func aRebuildWithoutTheRestoreFails() async throws {
    let result = try await swapDeviation(mutant: true)
    #expect(
      result.deviation > ContainerSimulation.threshold, "the mutant kept the post in place: the check proves nothing")
  }
}

/// How the post being read fared across a rebuild in the container, and the timelines built.
struct RebuildResult {
  var deviation: CGFloat
  var violations: [SimulationViolation]
  var builds: Int
}
