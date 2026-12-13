import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// How a profile's model runs its queries (decision 0002, "Profiles"): a cut page's real claim (from the second after
/// its oldest post) and the gap row below it, the cut second's posts on the next open, the end row's "No older posts
/// found" only after a complete end, the lists lookup, a tap while the newest query runs, the gap rows of the first
/// frame, query ends handled one after another, and an older query's posts as they arrive.
@MainActor @Suite(.hangCap)
struct ProfileTimelineModelQueryTests {
  let harness = ProfileModelHarness(label: "profile-query-alice")
  typealias Answer = FakeSync.QueryAnswer
  var alice: PublicKey { harness.alice.publicKey }
  func note(_ second: Int64) -> Event { harness.note(second) }

  /// A newest page cut short: its claim starts at the second after its oldest post.
  static let cut = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])

  // MARK: A cut page

  /// Nothing covered, 100 and 200 stored. The newest query's posts (950, 900) show before it ends; it ends cut, claiming
  /// 901 up. The gap row stands from 201 up to the cut second, above 200, and stays through a later query's end.
  @Test func aCutNewestPageWhoseBatchShowedFirstLeavesAGapRowThatStays() async throws {
    let store = RecordingStore([note(100), note(200)])
    let (session, sync) = try await harness.session(store)
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(coverage: [901...10_000], end: Self.cut), Answer()])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    await harness.store([note(950), note(900)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["950", "900", "200", "100"])
    await sync.finishQueries()
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    #expect(harness.rows(model) == ["950", "900", "gap 201", "200", "100"])
    #expect(model.coverage.floor == 901)
    model.shown?.loadGap(harness.end)
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(harness.rows(model) == ["950", "900", "gap 201", "200", "100"], "a later end removed the gap row")
  }

  /// The posts of a cut page's oldest second were shown: on the next open they show again, though the claim starts
  /// at the second after them.
  @Test func theCutSecondsPostsShowOnTheNextOpen() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(900), note(950)]))
    await sync.setCovered([901...10_000])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model)
    defer { task.cancel() }
    #expect(harness.rows(model) == ["950", "900"])
  }

  // MARK: The end row

  /// One relay holds nothing for the author and claims the whole window; another's page was cut. The coverage reaches
  /// 0, but the end row offers older posts until an older query ends complete.
  @Test func oneEmptyRelaysClaimDoesNotEndTheListWhileAnotherWasCut() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(100), note(200)]))
    await sync.setPostAnswers([Answer(events: [note(300)], coverage: [0...10_000], end: Self.cut), Answer()])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model)
    defer { task.cancel() }
    #expect(model.coverage.floor == 0)
    #expect(harness.end(model) == .more)
    model.shown?.loadGap(harness.end)
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(harness.end(model) == .exhausted)
  }

  /// The end row's tap while the newest query runs (a reopen shows "Load older posts" at once) asks the older posts
  /// now and shows the load.
  @Test func aTapWhileTheNewestQueryRunsAsksTheOlderPosts() async throws {
    let (session, sync) = try await harness.session(RecordingStore((4...6).map { note(Int64($0) * 100) }))
    await sync.setCovered([400...10_000])
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    #expect(harness.end(model) == .more)
    model.shown?.loadGap(harness.end)
    await eventually { await sync.postQueries.count == 2 }
    #expect(await sync.postQueries.last?.until == 400)
    #expect(harness.end(model) == .loading)
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning && !model.newestRunning }
  }

  /// Posts an older query brings show as the store takes them, while a relay still has not answered, as the end row's
  /// fill.
  @Test func anOlderQuerysPostsShowAsTheyArrive() async throws {
    let store = RecordingStore((3...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await harness.session(store)
    await sync.setCovered([300...10_000])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model)
    defer { task.cancel() }
    await sync.setHoldQueries(true)
    model.shown?.loadGap(harness.end)
    await eventually { await sync.postQueries.count == 2 }
    await harness.store([note(200)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
    #expect(model.olderRunning)
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
  }
}
