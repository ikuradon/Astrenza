import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// A relaunch keeps the saved read marker (decision 0002, "Reading position and unread badge"): the list must not report
/// its position before the restore landed, or the newest post at the top of the not yet restored list becomes the
/// reading position and every post counts as read. The app's list can appear before the source's first display frame
/// or after it; both orders must give the same unread count and position.
@MainActor
@Suite(.serialized)
struct HomeRelaunchUnreadTests {
  typealias Fix = HomeFixtures

  /// Thirty posts, 100 s apart; the saved post is the 15th newest, read 5 pt above the ruler, and the saved marker
  /// leaves the 10 newest posts unread.
  @Test(arguments: [true, false])
  func aRelaunchKeepsTheSavedUnreadCount(listFirst: Bool) throws {
    let alice = Fix.key(1)
    let page = (1...30).map { Fix.event(alice, Int64($0) * 100) }
    let saved = page[15]
    let marker = page[19]
    let order = { (event: Event) in HomeOrder(createdAt: event.createdAt, id: event.id) }
    let source = HomeTimelineSource(authors: [alice])
    source.start(page, cut: false)
    source.restore(
      HomeRestore(
        saved: HomeSavedPosition(post: saved.id, offset: -5, marker: order(marker)), order: order(saved)))
    let sim = ContainerSimulation(home: source, listFirst: listFirst)
    defer { sim.tearDown() }
    sim.step()
    sim.step()
    #expect(source.unreadCount == 10, "the read marker moved: \(source.unread.marker.map { $0.createdAt } ?? -1)")
    #expect(source.unread.marker == order(marker))
    let offset = try #require(sim.offset(of: HomeTimelineSource.rowID(saved.id)))
    #expect(abs(offset - -5) <= ContainerSimulation.threshold, "restored at \(offset)")
    #expect(source.savedPosition?.marker == order(marker))
  }
}
