import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The unread badge and "N new" from one count source (decision 0002, UX-2 "Unread badge"): the count the badge shows
/// after the pill's tap, and how it names a count past 999. The source's unread and new counts are the package's `HomeUnreadTests`.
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

  /// The badge names the exact count up to 999, then "999+", in its text and its accessible wording.
  @Test(arguments: [(999, "999"), (1_000, "999+"), (1_600, "999+")])
  func theBadgeNamesTheCountUpTo999(count: Int, shown: String) {
    #expect(TimelineUnreadBadge.title(count) == "↑ \(shown)")
    #expect(TimelineUnreadBadge.accessibilityLabel(count) == "\(shown) unread")
  }

  /// A relaunch whose span reached the store's capped count: the source keeps its count (the five posts above the
  /// marker and the capped span), and the badge names no number past 999, so a capped count never shows as an exact
  /// one.
  @Test mutating func aCappedSpanShowsAsMoreThan999() {
    let order = { (event: Event) in HomeOrder(createdAt: event.createdAt, id: event.id) }
    let newest = [Fix.event(alice, 10_300), Fix.event(alice, 10_200), Fix.event(alice, 10_100)]
    let around = [Fix.event(alice, 300), Fix.event(alice, 200), Fix.event(alice, 100)]
    let saved = around[2]
    let source = HomeTimelineSource(authors: [alice])
    source.start(
      HomeStoreWindow(
        read: HomeWindowRead(
          newest: newest, around: around, spanTotal: HomeStoreReads.countCap, tailUnloaded: false),
        spanUnread: HomeStoreReads.countCap))
    source.restore(
      HomeRestore(saved: HomeSavedPosition(post: saved.id, offset: 0, marker: order(saved)), order: order(saved)))
    tick(source)
    #expect(source.unreadCount == 5 + HomeStoreReads.countCap)
    let shown = TimelineUnreadBadge.shownCount(unread: source.unreadCount, new: source.newPostsCount)
    #expect(TimelineUnreadBadge.title(shown) == "↑ 999+")
    #expect(TimelineUnreadBadge.accessibilityLabel(shown) == "999+ unread")
  }
}
