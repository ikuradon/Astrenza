import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

// MARK: Where the next page starts

/// Relays that send fewer posts than asked, and final results that prove no more than their page showed.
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

  /// Page 1 ends for display with its claim 500 while a request runs on; the tap's page 2 claims 300, or nothing. Page
  /// 1's final result, still 500, proves nothing more: the cursor and the end row stay as page 2 left them, and the
  /// next tap asks from 300, not the range page 2 asked already.
  @Test func aFinalResultThatProvesNoMoreThanItsPageShowedLeavesALaterPagesCursor() async throws {
    let relay = FakeSync.pageRelay
    var first = AuthorPages.Result(lowerBound: 500, asked: [relay], answered: [relay], posts: 50)
    first.rest = 1
    let final = AuthorPages.Result(lowerBound: 500, asked: [relay], answered: [relay], posts: 50)
    let variants: [(second: AuthorPages.Result, cursor: Int64?)] = [
      (AuthorPages.Result(lowerBound: 300, asked: [relay], answered: [relay], posts: 50), 300), (page(nil).result, nil),
    ]
    for (second, cursor) in variants {
      let backend = FakeBackend()
      backend.timelineStore = RecordingStore((1...10).map { note(Int64($0) * 100) })
      let session = try AccountSession(account: FixtureData.account, backend: backend)
      await session.start()
      let sync = try #require(backend.lastSync)
      await sync.setAuthorPages([([], first), ([], second), page(nil)])
      await sync.setAuthorPageRests([1: ([], final)], hold: true)
      let model = ProfileTimelineModel(session: session, author: alice.publicKey)
      let task = await running(model)
      defer { task.cancel() }
      let shown = try #require(model.shown)
      shown.tick(now: 1)
      shown.loadGap(end)
      await eventually { model.pagesFetched == 2 && !model.fetching }
      #expect(model.cursor == cursor)

      await sync.finishAuthorPageRests()
      await eventually { model.restsTaken == 1 }
      #expect(model.cursor == cursor, "page 1's final result moved the cursor back up over page 2")
      shown.tick(now: 2)
      #expect(end(shown) == (cursor == nil ? .exhausted : .more))
      guard cursor != nil else { continue }
      shown.loadGap(end)
      await eventually { model.pagesFetched == 3 && !model.fetching }
      #expect(await sync.authorPageCalls.map(\.until) == [nil, 500, 300])
    }
  }
}
