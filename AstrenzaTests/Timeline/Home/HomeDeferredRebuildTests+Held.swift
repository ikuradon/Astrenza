import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

// MARK: - More than one new list while a fallback holds

extension HomeDeferredRebuildTests {
  /// Home relaunched on a saved post whose deletion is stored (bob's 31st post), so the 30th holds as its fallback at the
  /// ruler, shown in the frame-stepped container; the model runs off screen. Returns the model's run, the source shown,
  /// its container, the saved position and the fallback's row.
  private func relaunchOnAFallback(
    store: RecordingStore, positions: HeldHomePosition, configure: (HomeTimelineModel) -> Void = { _ in }
  ) async throws -> HeldLaunch {
    let original = world.shownNote(31)
    let deletion = world.bob.sign(createdAt: 9_000, kind: 5, tags: [["e", original.id.hex]], content: "")
    store.add([deletion])
    backend.timelineStore = store
    let marker = world.shownNote(40)
    let saved = HomeSavedPosition(
      post: original.id, offset: -37.5, marker: HomeOrder(createdAt: marker.createdAt, id: marker.id))
    try positions.saveHomePosition(saved)
    backend.positions = positions
    let (session, sync) = try await world.homeSession()
    let model = world.steppedModel(session)
    configure(model)
    let (run, started) = await world.running(model)
    let shown = try #require(started)
    let sim = ContainerSimulation(home: shown)
    let fallback = HomeTimelineSource.rowID(world.shownNote(30).id)
    let offset = try #require(sim.offset(of: fallback), "the fallback does not show")
    try #require(abs(offset) <= ContainerSimulation.threshold, "the fallback did not land")
    try #require(shown.savedPosition == saved, "the fallback was saved before the rebuild")
    return HeldLaunch(
      session: session, sync: sync, model: model, run: run, shown: shown, sim: sim, saved: saved, fallback: fallback,
      offset: offset)
  }

  /// Two follows swaps while Home is hidden after a relaunch placed a fallback. The list the first one builds is never
  /// shown (`showsBetween` false): it placed nothing and reported no reading position, so the second rebuild places
  /// the post that list would have placed, the one the user was shown, within 1 pt, and still saves the original with
  /// its marker. With that list shown in between (the control), it reported its position, as for one rebuild.
  @Test(arguments: [false, true])
  func twoRebuildsWhileAFallbackHoldsKeepThePostTheUserWasShown(showsBetween: Bool) async throws {
    let launch = try await relaunchOnAFallback(store: RecordingStore(world.stored()), positions: HeldHomePosition())
    defer { launch.run.cancel() }
    let model = launch.model
    await world.swap(launch.session, launch.sync)
    await eventually { model.source !== launch.shown }
    let between = try #require(model.source)
    launch.sim.tearDown()
    var shownBetween: ContainerSimulation?
    if showsBetween {
      let sim = ContainerSimulation(home: between)
      sim.idle(2)
      try #require(between.readingAnchor?.rowID == launch.fallback, "the list in between reported another row")
      shownBetween = sim
    } else {
      try #require(between.readingAnchor == nil, "the list in between reported a reading position")
    }
    await world.swap(launch.session, launch.sync)
    await eventually { model.source !== between }
    let rebuilt = try #require(model.source)
    shownBetween?.tearDown()
    let sim = ContainerSimulation(home: rebuilt)
    defer { sim.tearDown() }
    sim.idle(2)
    let deviation = abs((sim.offset(of: launch.fallback) ?? .infinity) - launch.offset)
    #expect(deviation <= ContainerSimulation.threshold, "the post the user was shown moved \(deviation) pt")
    #expect(rebuilt.savedPosition == launch.saved, "the rebuilt list saved another position")
    #expect(rebuilt.unread.marker == launch.saved.marker, "the rebuilds moved the read marker")
  }

  /// Settings saved while a fallback holds restart the sync, and the restarted run cannot read its first page: the
  /// restarted list shows no post, yet it keeps the original saved and the read marker. Once the store reads again, a
  /// newer post shows and the list reports it; a background save still saves the original, and the newer post is
  /// unread. The `rebuildSavesFallback` mutant does not carry the hold: the newer post is saved.
  @Test(arguments: [false, true])
  func aRestartThatCannotReadItsFirstPageKeepsTheHold(mutant: Bool) async throws {
    let store = RecordingStore(world.stored())
    let positions = HeldHomePosition()
    let launch = try await relaunchOnAFallback(store: store, positions: positions) { $0.rebuildSavesFallback = mutant }
    let model = launch.model
    launch.sim.tearDown()
    store.setFailing(true)
    var settings = launch.session.settings
    settings.outboxBudget = 12
    try await launch.session.apply(settings)
    let restartedSync = try #require(backend.lastSync)
    try #require(restartedSync !== launch.sync)
    await restartedSync.setAuthors([world.alice.publicKey, world.bob.publicKey])
    await restartedSync.finishDiscovery()
    await eventually { launch.session.homeStarts == 2 }
    launch.run.cancel()
    await launch.run.value
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.source.map { $0 !== launch.shown } ?? false }
    let restarted = try #require(model.source)
    try #require(!restarted.rows.contains { $0.content.isPost }, "the restarted list read its first page")
    store.setFailing(false)
    let newer = world.note(world.alice, 9_500)
    store.add([newer])
    await eventually { await restartedSync.storedSubscriberCount == 1 }
    await restartedSync.store([newer])
    await eventually { restarted.materializer.post(newer.id) != nil }
    restarted.tick(now: ContainerSimulation.startTime + 1)
    let row = HomeTimelineSource.rowID(newer.id)
    try #require(restarted.index(of: row) != nil, "the newer post does not show")
    restarted.readingAnchor = TimelineAnchor(rowID: row, offset: 0)
    let saves = positions.log.filter { $0 == "saved" }.count
    model.savePosition()
    await eventually { positions.log.filter { $0 == "saved" }.count > saves }
    let savedNow = try positions.homePosition()
    if mutant {
      #expect(savedNow != launch.saved, "the mutant kept the original: the check proves nothing")
      return
    }
    #expect(savedNow == launch.saved, "the restarted list saved the newer post")
    #expect(restarted.unread.marker == launch.saved.marker, "the restarted list moved the read marker")
    #expect(restarted.unreadCount == 1, "the newer post was read")
  }
}

/// A relaunch on a fallback, run by the model off screen, and shown in the container.
@MainActor
struct HeldLaunch {
  let session: AccountSession
  let sync: FakeSync
  let model: HomeTimelineModel
  let run: Task<Void, Never>
  let shown: HomeTimelineSource
  let sim: ContainerSimulation
  let saved: HomeSavedPosition
  let fallback: TimelineRowID
  /// The fallback's offset from the ruler as it landed.
  let offset: CGFloat
}
