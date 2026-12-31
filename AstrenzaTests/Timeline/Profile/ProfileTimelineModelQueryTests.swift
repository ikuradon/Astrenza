import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// How a profile's model runs its queries (decision 0002, "Profiles"): a cut page's real claim (from the second after
/// its oldest post), the cut second's posts on the next open and in an empty list's fill, the end row's "No older posts
/// found" only after a complete end, the lists lookup, older posts asked while the newest query runs, query ends
/// handled one after another, and an older query's posts as they arrive, with the stretch it still loads asked for only
/// once.
@MainActor @Suite(.hangCap)
struct ProfileTimelineModelQueryTests {
  let harness = ProfileModelHarness(label: "profile-query-alice")
  typealias Answer = FakeSync.QueryAnswer
  var alice: PublicKey { harness.alice.publicKey }
  func note(_ second: Int64) -> Event { harness.note(second) }

  /// A newest page cut short: its claim starts at the second after its oldest post.
  static let cut = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])

  // MARK: A cut page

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
  /// 0, but older posts are still asked for until an older query ends complete.
  @Test func oneEmptyRelaysClaimDoesNotEndTheListWhileAnotherWasCut() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(100), note(200)]))
    await sync.setPostAnswers([Answer(events: [note(300)], coverage: [0...10_000], end: Self.cut), Answer()])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model)
    defer { task.cancel() }
    #expect(model.coverage.floor == 0)
    #expect(harness.end(model) == .loading)
    model.shown?.readerComes()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(harness.end(model) == .exhausted)
  }

  /// A reader who reaches the end while the newest query runs does not wait for it.
  @Test func theOlderPostsAreAskedForWhileTheNewestQueryRuns() async throws {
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
    model.shown?.readerComes()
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
    model.shown?.readerComes()
    await eventually { await sync.postQueries.count == 2 }
    await harness.store([note(200)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
    #expect(model.olderRunning)
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
  }

  /// A reopen covered from 400, the newest query running; an older query asks below 400 and its 300 and 200 show. The
  /// newest query ends first: the stretch the older query still loads is not asked for a second time. It ends cut,
  /// claiming 301 up: what it left out, from its cut second down, is asked for as the reader comes near.
  @Test func aStretchAnOlderQueryStillLoadsIsAskedForOnlyOnceItEndedShort() async throws {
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
    let shown = try #require(model.shown)
    shown.readerComes()
    await eventually { await sync.heldQueryCount == 3 }
    await harness.store([note(300), note(200)], in: store, sync, model: model)
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"])
    await sync.finishQueries(first: 2)
    await eventually { model.endsHandled == 1 && !model.newestRunning }
    #expect(model.olderRunning)
    shown.readerComes(near: try #require(shown.row(at: 200)))
    #expect(model.holesToLoad.isEmpty && !model.holeRunning, "the stretch still loading was asked for again")
    await sync.finishQueries()
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    shown.readerComes(near: try #require(shown.row(at: 200)))
    await eventually { model.endsHandled == 3 }
    #expect(await sync.postQueries.last == PostListSubject.author(alice).spec(until: 300))
    #expect(harness.rows(model) == ["600", "500", "400", "300", "200"], "a row marks the stretch")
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
    #expect(lists.kinds.sorted() == [0, 3, 10_001, 10_002])
    #expect(lists.pages == 1)
    #expect(!lists.recordsCoverage, "the lists query records coverage")
  }

  /// The relays asked first have neither their profile nor where they write: both are looked for once more, at once, and
  /// the relays found there are asked for the posts.
  @Test func whatTheirRelaysLackIsLookedForOnTheIndexRelays() async throws {
    let (session, sync) = try await harness.session(RecordingStore([note(100)]))
    let profile = harness.alice.sign(createdAt: 50, kind: 0, content: #"{"name":"Alice"}"#)
    let relays = harness.alice.sign(
      createdAt: 50, kind: 10_002, tags: [["r", "wss://relay.example.org", "write"]], content: "")
    await sync.setRelayProfiles([profile, relays])
    let model = ProfileTimelineModel(session: session, author: alice)
    let task = await harness.running(model, ends: 2)
    defer { task.cancel() }
    #expect(await sync.profileLookups.asked == [[alice]])
    #expect(await sync.postQueries.count == 2)
    #expect(harness.rows(model) == ["100"])
    #expect(model.replies?.profile?.row?.header.profile?.name == "Alice")
  }

  /// Two queries end together (the newest and an older one): the second's end reads the coverage only once the first's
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
    model.shown?.readerComes()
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
