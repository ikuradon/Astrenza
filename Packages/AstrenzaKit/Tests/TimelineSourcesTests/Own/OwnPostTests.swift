import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The account's own posts in Home (spec "Home", own posts): shown like everyone's, never unread, and gone at once when
/// the account deletes them.
@MainActor @Suite(.hangCap)
struct OwnPostTests {
  typealias Fix = HomeFixtures
  let me = Fix.key(1)
  let bob = Fix.key(2)

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// A post or a reply written while the reader is further down: its row goes in above and the pill stays as it is.
  @Test func whatTheAccountWritesShowsOnTopAndIsNotUnread() {
    let page = [Fix.event(bob, 100), Fix.event(bob, 200), Fix.event(me, 300)]
    let source = HomeTimelineSource(authors: [me, bob], account: me)
    source.start(page, cut: false)
    source.tick(now: 1)
    source.readingAnchor = TimelineAnchor(rowID: ids(page)[0], offset: -40)
    let post = Fix.event(me, 400)
    let reply = Fix.event(me, 500, tags: [["e", page[0].id.hex, "", "reply"], ["p", bob.hex]])
    source.receive([post, reply])
    source.tick(now: 2)
    #expect(source.rowIDs == ids([reply, post, page[2], page[1], page[0]]))
    #expect(source.unreadCount == 0)
    source.receive([Fix.event(bob, 600)])
    source.tick(now: 3)
    #expect(source.unreadCount == 1)
  }

  /// A momentum holds the row of an own post like any other, and it is not counted while it waits.
  @Test func anOwnPostHeldByAMomentumIsNotCounted() {
    let source = HomeTimelineSource(authors: [me, bob], account: me)
    source.start([Fix.event(bob, 100)], cut: false)
    source.tick(now: 1)
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    source.tick(now: 2)
    let post = Fix.event(me, 200)
    source.receive([post])
    source.tick(now: 3)
    #expect(source.rowIDs.count == 1 && source.unreadCount == 0)
    hold.decelerating = false
    source.tick(now: 4)
    #expect(source.rowIDs.first == ids([post])[0] && source.unreadCount == 0)
  }

  /// The account's deletion of a post on screen applies in the next tick; another author's waits until its row left the
  /// screen (R11), and a momentum holds both.
  @Test func theAccountsDeletionLeavesTheScreenAtOnce() {
    let page = [Fix.event(bob, 300), Fix.event(me, 200), Fix.event(bob, 100)]
    let source = HomeTimelineSource(authors: [me, bob], account: me)
    source.start(page, cut: false)
    source.tick(now: 1)
    let hold = FakeHold()
    hold.onScreen = true
    hold.decelerating = true
    source.growthHold = hold
    source.tick(now: 2)
    source.receive([Fix.deletion(me, 400, of: [page[1].id]), Fix.deletion(bob, 401, of: [page[2].id])])
    source.tick(now: 3)
    #expect(source.rowIDs == ids(page), "a row left during a momentum")
    hold.decelerating = false
    source.tick(now: 4)
    #expect(source.rowIDs == ids([page[0], page[2]]))
  }

  @Test func theAccountsDeletionLeavesItsProfileAtOnce() {
    let page = [Fix.event(me, 200), Fix.event(me, 100)]
    let source = HomeTimelineSource(profile: ProfileHeader(author: me), tab: .posts, account: me)
    source.start(page, cut: false)
    source.tick(now: 1)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.receive([Fix.deletion(me, 400, of: [page[0].id])])
    source.tick(now: 2)
    #expect(source.rowIDs == [ProfileListState.headerRowID] + ids([page[1]]) + [HomeTimelineSource.gapRowID])
  }

  /// The stored posts no read loaded are counted without the account's own too: the span between a saved position and
  /// the newest page, and the range never shown at the top of the list. An account that follows nobody has no unread.
  @Test func theStoresUnreadCountsLeaveTheAccountsPostsOut() throws {
    let alice = HomeWindowWorld.alice
    let own = TestSigner(label: "own-posts-me")
    let world = HomeWindowWorld(authors: [alice.publicKey, own.publicKey])
    // Around the second 100 the window reads up to 600, and the newest page starts above 640: the span holds both.
    let read = world.notes(1...605)[505]
    let mine = world.notes(606...625, by: own)
    world.notes(626...750)
    let marker = HomeWindowWorld.order(read)
    let account = own.publicKey
    let window = try HomeStoreReads.window(
      world.store, authors: world.authors, account: account, around: marker, marker: marker)
    let everyone = try HomeStoreReads.window(world.store, authors: world.authors, around: marker, marker: marker)
    #expect(everyone.spanUnread - window.spanUnread == mine.count && window.spanUnread > 0)
    #expect(everyone.read.spanTotal == window.read.spanTotal)

    let range = try #require(
      HomeUnreadRange(
        upper: HomeOrder(createdAt: 640, id: read.id), lower: HomeOrder(createdAt: 600, id: read.id)))
    let request = HomeRangeCountRequest(range: range, number: 1)
    let all = try HomeStoreReads.rangeCount(world.store, authors: world.authors, request: request)
    let unread = try HomeStoreReads.rangeCount(
      world.store, authors: world.authors, account: account, request: request)
    #expect(all - unread == mine.count && unread > 0)
    #expect(try HomeStoreReads.rangeCount(world.store, authors: [account], account: account, request: request) == 0)
  }
}
