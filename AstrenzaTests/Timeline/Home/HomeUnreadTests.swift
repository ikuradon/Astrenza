import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The unread badge and "N new" from one count source (decision 0002, UX-2 "Unread badge"): posts above the newest
/// post read are unread; the top posts that arrived since the pill's last tap are the new ones among them; both fall as
/// the user reads up; the badge's tap jumps to the newest post.
@MainActor
struct HomeUnreadTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private var time = 1_000.0

  private mutating func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  /// A source and the posts it was given.
  struct Fixture {
    let source: HomeTimelineSource
    let page: [Event]
    let newer: [Event]
  }

  /// A first page of three, then three newer posts: all six rows shown, the three new ones unread and new.
  private mutating func sourceWithThreeNew(mutant: HomeTimelineMutant? = nil) -> Fixture {
    let page = [Fix.event(alice, 100), Fix.event(alice, 200), Fix.event(alice, 300)]
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    source.start(page, cut: false)
    tick(source)
    source.readingAnchor = TimelineAnchor(rowID: row(page[2]), offset: 0)
    let newer = [Fix.event(bob, 400), Fix.event(bob, 500), Fix.event(bob, 600)]
    source.receive(newer)
    tick(source)
    return Fixture(source: source, page: page, newer: newer)
  }

  @Test mutating func readingUpLowersTheUnreadAndNewCounts() {
    let fixture = sourceWithThreeNew()
    let (source, page, newer) = (fixture.source, fixture.page, fixture.newer)
    #expect(source.unreadCount == 3 && source.newPostsCount == 3)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[1]), offset: -10)
    #expect(source.unreadCount == 1 && source.newPostsCount == 1)
    // Reading down again does not make a post unread.
    source.readingAnchor = TimelineAnchor(rowID: row(page[0]), offset: 0)
    #expect(source.unreadCount == 1 && source.newPostsCount == 1)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[2]), offset: 0)
    #expect(source.unreadCount == 0 && source.newPostsCount == 0)
    #expect(source.newPostAuthors.isEmpty)
  }

  /// The pill's tap acknowledges "N new"; the badge keeps every unread post, and new posts after that count as new.
  @Test mutating func thePillTapLeavesTheUnreadPosts() {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    source.acknowledgeNewPosts()
    #expect(source.newPostsCount == 0 && source.unreadCount == 3)
    #expect(TimelineUnreadBadge.shownCount(unread: source.unreadCount, new: source.newPostsCount) == 3)
    source.receive([Fix.event(alice, 700)])
    tick(source)
    #expect(source.newPostsCount == 1 && source.unreadCount == 4)
    // While the pill shows new posts, the badge is hidden.
    #expect(TimelineUnreadBadge.shownCount(unread: source.unreadCount, new: source.newPostsCount) == 0)
  }

  /// Top posts held by a momentum are unread before they show; the badge's tap ends the momentum, shows them, and asks
  /// for a jump (holding nothing) to the newest post, in the batch that shows them; every post is then read.
  @Test mutating func theBadgeTapJumpsToTheNewestPostAfterTheHeldPostsShow() {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    tick(source)
    let held = Fix.event(alice, 800)
    source.receive([held])
    tick(source)
    #expect(source.index(of: row(held)) == nil && source.unreadCount == 4)
    var jumps: [TimelineAnchor?] = []
    source.addApplyObserver { _ in jumps.append(source.pendingRestore) }
    source.jumpToNewest()
    #expect(!hold.decelerating, "the tap did not end the momentum")
    #expect(source.newPostsCount == 0)
    tick(source)
    #expect(source.rowIDs.first == row(held))
    #expect(jumps == [TimelineAnchor(rowID: row(held), offset: 0)], "the jump did not come with the batch")
    #expect(!source.pendingRestoreHolds)
    #expect(source.unreadCount == 0 && source.unread.marker == HomeOrder(createdAt: held.createdAt, id: held.id))
  }

  /// A jump with nothing to show still comes in a batch of its own.
  @Test mutating func theBadgeTapJumpsAtRest() {
    let fixture = sourceWithThreeNew()
    let (source, newer) = (fixture.source, fixture.newer)
    var batches = 0
    source.addApplyObserver { _ in batches += 1 }
    source.jumpToNewest()
    tick(source)
    #expect(batches == 1 && source.pendingRestore == TimelineAnchor(rowID: row(newer[2]), offset: 0))
    #expect(source.unreadCount == 0)
    tick(source)
    #expect(batches == 1)
  }

  /// The `unreadIgnoresReading` mutant: the read marker stays where the first page put it.
  @Test mutating func theMutantIgnoresReadingUp() {
    let fixture = sourceWithThreeNew(mutant: .unreadIgnoresReading)
    let (source, newer) = (fixture.source, fixture.newer)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[2]), offset: 0)
    #expect(source.unreadCount == 3)
  }

  /// A restore brings the saved read marker: the posts above it are unread at relaunch, not new.
  @Test mutating func aRestoreBringsTheReadMarker() {
    let page = (1...6).map { Fix.event(alice, Int64($0) * 100) }
    let source = HomeTimelineSource(authors: [alice])
    source.start(page, cut: false)
    let marker = HomeOrder(createdAt: page[3].createdAt, id: page[3].id)
    source.restore(
      HomeRestore(
        saved: HomeSavedPosition(post: page[1].id, offset: -5, marker: marker),
        order: HomeOrder(createdAt: page[1].createdAt, id: page[1].id)))
    tick(source)
    #expect(source.unreadCount == 2 && source.newPostsCount == 0)
    source.readingAnchor = TimelineAnchor(rowID: row(page[1]), offset: -5)
    #expect(source.unreadCount == 2, "reading below the marker moved it down")
    #expect(source.savedPosition == HomeSavedPosition(post: page[1].id, offset: -5, marker: marker))
  }
}
