import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// How a profile's model runs its queries (decision 0002, "Profiles"): a cut page's real claim (from the second after
/// its oldest post) and the gap row below it, the cut second's posts on the next open and in an empty list's fill,
/// the end row's "No older posts found" only after a complete end, the lists lookup, a tap while the newest query
/// runs, the gap rows of the first frame, query ends handled one after another, and an older query's posts as they
/// arrive, with no gap row for the stretch it still loads (after another load's end) and a gap row where its own cut
/// end leaves a hole.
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

  /// An empty list's load cut at 900: the store holds 900 before the end, but its batch reaches the lists only after
  /// the fill ended. The fill's store read takes it from the cut second, so nothing of the load is left to wait.
  @Test func theFillReadsTheCutSecondOfAnEmptyListsLoad() async throws {
    let store = RecordingStore([])
    let (session, sync) = try await harness.session(store)
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(coverage: [901...10_000], end: Self.cut)])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    await harness.store([note(950)], in: store, sync, model: model)
    let late = note(900)
    store.add([late])
    await sync.finishQueries()
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    #expect(harness.rows(model) == ["950", "900"], "the fill's read left out the cut second")
    await sync.store([late])
    #expect(harness.rows(model) == ["950", "900"])
    #expect(model.replies?.waitingLateCount == 0)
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

  /// A reopen covered from 400, the newest query running; the end row's tap asks below 400 and its 300 and 200 show.
  /// The newest query ends first: the stretch the older query still loads gets no gap row. Then the older one ends.
  @Test func noGapRowStandsForTheStretchAnOlderQueryStillLoads() async throws {
    let store = RecordingStore((4...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await harness.session(store)
    await sync.setCovered([400...10_000])
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(), Answer(coverage: [201...10_000], end: Self.cut)])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    model.shown?.loadGap(harness.end)
    await eventually { await sync.heldQueryCount == 3 }
    await harness.store([note(300), note(200)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
    await sync.finishQueries(first: 2)
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    #expect(model.olderRunning)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"], "a gap row for the stretch still loading")
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
  }

  /// A reopen covered from 400; the end row's tap asks below 400, its 300 and 200 show, and it ends cut, claiming 301 up.
  /// Its own end does not filter: the hole from 201 to its cut second gets a gap row above 200, as any cut page leaves.
  @Test func anOlderQueryCutShortLeavesAGapRowAtItsOwnEnd() async throws {
    let store = RecordingStore((4...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await harness.session(store)
    await sync.setCovered([400...10_000])
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(), Answer(coverage: [301...10_000], end: Self.cut)])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    await sync.finishQueries(first: 2)
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    model.shown?.loadGap(harness.end)
    await eventually { await sync.heldQueryCount == 1 }
    await harness.store([note(300), note(200)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(
      harness.rows(model) == ["600", "500", "400", "300", "gap 201", "200"], "the cut older page left no gap row")
  }

  /// Covered 100 to 200 and from 400: 600, 500, the gap row from 201, 150. The gap row's tap and the end row's tap (the
  /// older query asks below 150) run together; the older query's 50 and 40 show. The gap load ends first and fills
  /// its hole: it adds no gap row at or below 150 for the stretch the older query still loads.
  @Test func aGapLoadEndingWhileAnOlderQueryRunsAddsNoGapRowBelowItsUpperEnd() async throws {
    let store = RecordingStore([note(150), note(500), note(600)])
    let (session, sync) = try await harness.session(store)
    await sync.setCovered([100...200, 400...10_000])
    await sync.setHoldQueries(true)
    await sync.setPostAnswers([Answer(), Answer(coverage: [100...10_000]), Answer(coverage: [0...10_000])])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    await sync.finishQueries(first: 2)
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    #expect(harness.rows(model) == ["600", "500", "gap 201", "150"])
    model.shown?.loadGap(HomeGap.rowID(lowerBound: 201))
    await eventually { await sync.heldQueryCount == 1 }
    model.shown?.loadGap(harness.end)
    await eventually { await sync.heldQueryCount == 2 }
    #expect(model.olderRunning)
    await harness.store([note(50), note(40)], in: store, sync, model: model)
    await sync.finishQueries(first: 1)
    await eventually { model.endsHandled == 2 }
    #expect(model.olderRunning)
    #expect(harness.rows(model) == ["600", "500", "150", "50", "40"], "a gap row for the stretch still loading")
    await sync.finishQueries()
    await eventually { model.endsHandled == 3 && !model.olderRunning }
    #expect(harness.rows(model) == ["600", "500", "150", "50", "40"])
  }

  // MARK: The queries

  /// The header's lists are one page per relay of kinds 0, 3 and 10002 that records no coverage: a lookup.
  @Test func theListsQueryIsALookupOfOnePage() async throws {
    let (session, sync) = try await harness.session(RecordingStore([]))
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model)
    defer { task.cancel() }
    let lists = try #require(await sync.queries.map(\.spec).first { !$0.kinds.contains(1) })
    #expect(lists.authors == [alice])
    #expect(lists.kinds.sorted() == [0, 3, 10_002])
    #expect(lists.pages == 1)
    #expect(!lists.recordsCoverage, "the lists query records coverage")
  }

  /// The gap rows the coverage shows when the profile opens are in its first frame, before any query ended.
  @Test func theGapRowsKnownAtOpenShowWithTheFirstFrame() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(150), note(450), note(500)]))
    await sync.setCovered([100...200, 400...600])
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.replies != nil }
    #expect(harness.rows(model) == ["500", "450", "gap 201", "150"])
    #expect(model.endsReceived == 0)
  }

  /// Two queries end together (the newest and a gap row's): the second's end reads the coverage only once the first's
  /// was handled.
  @Test func queryEndsAreHandledOneAfterAnother() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(150), note(450), note(500)]))
    await sync.setCovered([100...200, 400...600])
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually {
      let held = await sync.heldQueryCount
      return model.replies != nil && held == 2
    }
    _ = harness.rows(model)
    model.replies?.loadGap(HomeGap.rowID(lowerBound: 201))
    await eventually { await sync.heldQueryCount == 3 }
    await sync.setHoldCoverage(true)
    await sync.finishQueries()
    await eventually {
      let held = await sync.heldCoverageCount
      return model.endsReceived == 2 && held >= 1
    }
    // The second end's handling had its turns to run.
    for _ in 0..<100 { await Task.yield() }
    #expect(await sync.heldCoverageCount == 1, "a second end read the coverage while the first was handled")
    await sync.releaseCoverage()
    await eventually { model.endsHandled == 2 }
  }
}
