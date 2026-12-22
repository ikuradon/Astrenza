import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

extension ProfileTimelineModelTests {
  /// More stored posts than a page: the next pages come from the store as the reader nears the end, and no relay is
  /// asked before they are all shown.
  @Test func storedPostsLoadPageByPageBeforeAnyRelayIsAsked() async throws {
    let count = 2 * ProfileFeed.pageLimit + 50
    let (session, sync) = try await session(RecordingStore((1...count).map { note(Int64($0)) }))
    await sync.setCovered([0...10_000])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    #expect(shownPosts(shown).count == ProfileFeed.pageLimit)
    for page in [2 * ProfileFeed.pageLimit, count] {
      shown.readerComes()
      await eventually { model.replies?.materializer.order.count == page && !model.olderRunning }
    }
    #expect(shownPosts(shown) == (1...Int64(count)).reversed())
    #expect(end(shown) == .exhausted)
    #expect(await sync.postQueries.count == 1, "a relay was asked for stored posts")
  }

  /// A pull asks the newest posts again and shows them, also where their place is on screen; it ends with them there.
  @Test func aPullBringsTheNewestPosts() async throws {
    let (session, sync) = try await session(RecordingStore([note(100)]))
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    let hold = FakeHold()
    hold.onScreen = true
    shown.growthHold = hold
    await sync.setPostAnswers([FakeSync.QueryAnswer(events: [note(200)])])
    shown.refresh()
    await eventually { !shown.isRefreshing }
    #expect(shownPosts(shown) == [200, 100])
    #expect(await sync.postQueries.map(\.until) == [nil, nil])
  }
}
