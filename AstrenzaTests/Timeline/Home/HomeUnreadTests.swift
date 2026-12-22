import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// How the pill names its count (spec H7). The count itself is the package's `HomeUnreadTests`.
@MainActor
struct HomeUnreadTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)

  /// The pill names the exact count up to 999, then "999+", in its text and its accessible wording.
  @Test(arguments: [(999, "999"), (1_000, "999+"), (1_600, "999+")])
  func thePillNamesTheCountUpTo999(count: Int, shown: String) {
    #expect(TimelineUnreadPill.title(count) == "↑ \(shown)")
    #expect(TimelineUnreadPill.accessibilityLabel(count) == "\(shown) unread")
  }

  /// A relaunch whose span reached the store's capped count: the source keeps its count (the five posts above the
  /// marker and the capped span), and the pill names no number past 999, so a capped count never shows as an exact
  /// one.
  @Test func aCappedSpanShowsAsMoreThan999() {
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
    source.tick(now: 1_000)
    #expect(source.unreadCount == 5 + HomeStoreReads.countCap)
    #expect(TimelineUnreadPill.title(source.unreadCount) == "↑ 999+")
    #expect(TimelineUnreadPill.accessibilityLabel(source.unreadCount) == "999+ unread")
  }
}
