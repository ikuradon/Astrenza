import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

// MARK: Where the next page starts

/// Relays that send fewer posts than asked.
extension ProfileTimelineModelTests {
  /// A page no relay filled claims nothing, so the list shows every stored post, the older ones too; but a relay may
  /// have cut its answer short without saying so: the end row still offers an older page, and its tap asks from where
  /// the relays reached (800), not below the oldest post shown, so the range between is asked for.
  @Test func aPageNoRelayFilledStillOffersAnOlderPageFromWhereItsRelaysReached() async throws {
    backend.timelineStore = RecordingStore([note(50), note(100)] + (8...10).map { note(Int64($0) * 100) })
    let (session, sync) = try await session()
    let relay = FakeSync.pageRelay
    let reached = AuthorPages.Result(reached: 800, asked: [relay], answered: [relay], posts: 3)
    await sync.setAuthorPages([([], reached), page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(model.bound == .all)
    #expect(shownPosts(model.shown) == [1000, 900, 800, 100, 50])
    #expect(end(model.shown) == .more, "the end row said no older posts after a page no relay filled")
    let shown = try #require(model.shown)
    shown.loadGap(end)
    await eventually { model.pagesFetched == 2 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, 800])
  }
}
