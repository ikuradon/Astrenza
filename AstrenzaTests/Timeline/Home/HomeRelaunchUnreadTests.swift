import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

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

  /// A deletion of the saved post reached the source before its first tick (a batch stored while the first page was
  /// read): the post's row never shows. The restore moves to the nearest older post, at the ruler, and the list reports
  /// its reading position from then on; that post stands in for the saved one until the user acts, so the user's scroll
  /// to the top reads the posts above.
  @Test func aRestoreWhosePostWasDeletedBeforeItsRowShowedMovesToTheOlderPost() throws {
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
    source.receive([Fix.deletion(alice, 3_100, of: [saved.id])])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.step()
    sim.step()
    #expect(source.index(of: HomeTimelineSource.rowID(saved.id)) == nil)
    #expect(source.pendingRestore == nil, "the restore does not wait for a row that never shows")
    let older = HomeTimelineSource.rowID(page[14].id)
    let offset = try #require(sim.offset(of: older))
    #expect(abs(offset) <= ContainerSimulation.threshold, "restored at \(offset)")
    #expect(source.readingAnchor?.rowID == older)
    #expect(source.unreadCount == 10)
    #expect(source.savedPosition?.post == saved.id, "the post standing in for the saved one was saved")
    sim.momentum.isTracking = true
    for _ in 0..<40 { sim.step(scroll: -400) }
    sim.momentum.isTracking = false
    sim.idle(5)
    #expect(source.unreadCount == 0, "the posts above were read")
    #expect(source.savedPosition?.post == page[29].id)
  }

  /// The batches the first page's read held bring the saved post's deletion and a post just older than it, which waits
  /// as a late insert (its place is on screen): the restore moves to the nearest older post that has a row, not to the
  /// waiting one, and the saved read marker stays.
  @Test func aRestoreMovesPastAPostThatWaitsAsALateInsert() throws {
    let alice = Fix.key(1)
    let page = (1...30).map { Fix.event(alice, Int64($0) * 100) }
    let saved = page[15]
    let marker = page[19]
    let waiting = Fix.event(alice, saved.createdAt - 50)
    let order = { (event: Event) in HomeOrder(createdAt: event.createdAt, id: event.id) }
    let source = HomeTimelineSource(authors: [alice])
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.start(page, cut: false)
    source.restore(
      HomeRestore(
        saved: HomeSavedPosition(post: saved.id, offset: -5, marker: order(marker)), order: order(saved)))
    source.receive([Fix.deletion(alice, 3_100, of: [saved.id]), waiting])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    #expect(source.index(of: HomeTimelineSource.rowID(waiting.id)) == nil, "the older post waits")
    sim.step()
    sim.step()
    #expect(source.pendingRestore == nil)
    let older = HomeTimelineSource.rowID(page[14].id)
    let offset = try #require(sim.offset(of: older))
    #expect(abs(offset) <= ContainerSimulation.threshold, "restored at \(offset)")
    #expect(source.unreadCount == 10, "the read marker moved: \(source.unread.marker.map { $0.createdAt } ?? -1)")
    #expect(source.unread.marker == order(marker))
    #expect(source.savedPosition?.marker == order(marker))
  }

  /// The deletion removed the only post of the first page: no post has a row, so the restore is dropped instead of
  /// waiting for good.
  @Test func aRestoreWithNoPostLeftIsDropped() {
    let alice = Fix.key(1)
    let saved = Fix.event(alice, 1_000)
    let order = HomeOrder(createdAt: saved.createdAt, id: saved.id)
    let source = HomeTimelineSource(authors: [alice])
    source.start([saved], cut: false)
    source.restore(HomeRestore(saved: HomeSavedPosition(post: saved.id, offset: 0, marker: order), order: order))
    #expect(source.pendingRestore != nil)
    source.receive([Fix.deletion(alice, 1_100, of: [saved.id])])
    source.tick(now: 1)
    #expect(source.rowIDs.allSatisfy { source.savablePost($0) == nil })
    #expect(source.pendingRestore == nil)
  }
}
