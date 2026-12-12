import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

// MARK: Where the next page starts

/// Relays that send fewer posts than asked, final results that prove no more than their page showed, and reposted notes
/// older than the bound.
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

  /// A reposted note older than the profile's bound (500) that the store inserts later fills the repost's card with
  /// its author's stored name; the author's own note a self-repost shows fills its card and becomes no row below the
  /// bound.
  @Test func aRepostedNoteBelowTheBoundFromALaterBatchFillsItsCard() async throws {
    let bob = TestSigner(label: "profile-model-bob")
    let target = bob.sign(createdAt: 50, kind: 1, content: "bob's note")
    let own = note(40)
    let repost = alice.sign(createdAt: 600, kind: 6, tags: [["e", target.id.hex]], content: "")
    let selfRepost = alice.sign(createdAt: 700, kind: 6, tags: [["e", own.id.hex]], content: "")
    let store = RecordingStore([
      repost, selfRepost, note(500), bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob of the example"}"#),
    ])
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(500)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    func card(_ post: Event) -> HomeRepostedNote? {
      guard case .repost(_, _, let note) = model.replies?.materializer.post(post.id)?.body else { return nil }
      return note
    }
    func held() -> [Int64] { model.replies?.materializer.order.map(\.createdAt) ?? [] }
    #expect(model.bound == .down(to: 500))
    #expect(held() == [700, 600, 500])
    #expect(card(repost) == nil && card(selfRepost) == nil, "a note was shown before it was stored")
    store.add([target, own])
    await sync.store([target, own])
    await eventually { card(repost) != nil && card(selfRepost) != nil }
    #expect(card(repost)?.profile?.name == "Bob of the example")
    #expect(held() == [700, 600, 500], "a reposted note below the bound became a row")
  }
}
