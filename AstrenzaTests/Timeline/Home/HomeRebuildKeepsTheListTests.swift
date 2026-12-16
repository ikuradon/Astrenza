import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Sync
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A follows swap's rebuild that must not replace the list shown (decision 0002, "Launch from the stored discovery
/// snapshot"): one taken when Home left finds Home on screen again (only a pull the user started after the swap was
/// found replaces it there), or one that cannot read the store. The shown list stays and keeps working, the swap waits
/// for the next time Home leaves the screen, and a run that ends leaves nothing feeding it.
@MainActor @Suite(.serialized, .hangCap)
struct HomeRebuildKeepsTheListTests {
  let world = HomeRebuildWorld()
  var backend: FakeBackend { world.backend }

  private func recordingStore() throws -> RecordingStore {
    try #require(backend.timelineStore as? RecordingStore)
  }

  /// Home leaves the screen and takes the swap; the rebuild's store reads wait, Home comes back, and the reads go on.
  /// The rebuild replaces nothing under the reader; the next time Home leaves, it rebuilds.
  @Test func aRebuildTakenWhenHomeLeftDoesNotReplaceTheListOnceHomeIsBack() async throws {
    let started = try await world.home(onScreen: true)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    let store = try recordingStore()
    await world.swap(driver.tabs.session, sync)
    let reads = store.reads.count
    store.setHolding(true)
    defer { store.setHolding(false) }
    model.disappeared()
    #expect(model.swapsTaken == 1, "leaving Home did not take the swap")
    await eventually { store.reads.count > reads }
    model.appeared()
    store.setHolding(false)
    await eventually { model.swapsTaken == 0 || model.source !== shown }
    #expect(model.source === shown, "the rebuild replaced the list while Home was shown")
    #expect(model.builds == 1)
    model.disappeared()
    await eventually { model.source !== shown }
    #expect(model.builds == 2)
    #expect(model.swapsTaken == 1)
  }

  /// The swap comes while a pull the user started before it spins; Home is left and shown again before the pull ends.
  /// That pull is not one started after the swap was found, so the list is not rebuilt under the reader when it ends.
  @Test func aSwapDuringASpinningPullIsNotRebuiltUnderTheReaderAfterATabAwayAndBack() async throws {
    let started = try await world.home(onScreen: true)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    await sync.setHoldRefreshes(true)
    shown.refresh()
    await eventually { await sync.heldRefreshCount == 1 }
    await world.swap(driver.tabs.session, sync)
    #expect(model.swapsTaken == 0, "the spinning pull took a swap found after it started")
    model.disappeared()
    model.appeared()
    #expect(model.swapsTaken == 1, "leaving Home did not take the swap")
    await sync.finishRefresh()
    await eventually { model.swapsTaken == 0 || model.source !== shown }
    #expect(model.source === shown, "the rebuild replaced the list under the reader")
    // A pull now is the user's, after the swap: it rebuilds once it ended.
    await sync.setHoldRefreshes(false)
    shown.refresh()
    await eventually { model.source !== shown }
    #expect(model.builds == 2)
  }

  /// The rebuild's timeline inputs cannot be read (the store does not open): the shown list stays, Home says so, and
  /// the swap waits; the next time Home leaves, the rebuild runs again.
  @Test func aRebuildWhoseInputsCannotBeReadKeepsTheList() async throws {
    let started = try await world.home(onScreen: false)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    backend.failTimelineStore = true
    await world.swap(driver.tabs.session, sync)
    await eventually { model.problem != nil }
    #expect(model.source === shown)
    #expect(model.swapsTaken == 0, "the failed rebuild kept the swap as taken")
    backend.failTimelineStore = false
    model.disappeared()
    await eventually { model.source !== shown }
    #expect(model.problem == nil)
    #expect(try #require(model.source).index(of: HomeTimelineSource.rowID(world.joiningNote(10).id)) != nil)
  }

  /// The rebuild's first page cannot be read: the list shown, with its rows, is not replaced by an empty one, and the
  /// swap waits; the next time Home leaves, the rebuild runs again.
  @Test func aRebuildWhoseFirstPageCannotBeReadKeepsTheList() async throws {
    let started = try await world.home(onScreen: false)
    let (driver, sync, shown) = (started.driver, started.sync, started.shown)
    defer { driver.stop() }
    let model = driver.tabs.home
    let rows = shown.rows.count
    try #require(rows > 0)
    let store = try recordingStore()
    store.setFailing(true)
    await world.swap(driver.tabs.session, sync)
    await eventually { model.swapsTaken == 0 || model.source !== shown }
    #expect(model.problem != nil, "Home does not say the store could not be read")
    #expect(model.source === shown, "the list was replaced by one whose page could not be read")
    #expect(shown.rows.count == rows)
    #expect(model.swapsTaken == 0, "the failed rebuild kept the swap as taken")
    store.setFailing(false)
    model.disappeared()
    await eventually { model.source !== shown }
    #expect(try !#require(model.source).rows.isEmpty)
  }

  /// After a failed rebuild the run goes on, and closing the account ends it: nothing keeps feeding the list, and the
  /// model is released.
  @Test func closingTheAccountAfterAFailedRebuildReleasesTheModel() async throws {
    backend.timelineStore = RecordingStore(world.stored())
    let (session, sync) = try await world.homeSession()
    weak var released: HomeTimelineModel?
    let task: Task<Void, Never>
    do {
      let model = world.steppedModel(session)
      released = model
      let (running, shown) = await world.running(model)
      task = running
      try #require(shown != nil)
      backend.failTimelineStore = true
      await world.swap(session, sync)
      await eventually { model.problem != nil }
      #expect(model.source === shown)
    }
    task.cancel()
    await task.value
    await session.stop()
    await eventually { released == nil }
  }
}
