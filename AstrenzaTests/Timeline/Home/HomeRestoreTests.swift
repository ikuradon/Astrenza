import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Store
import StoreCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The home reading position (decision 0002, UX-2): the first page of a relaunch reads down to the saved post, the
/// source restores it at its saved offset, and when it is not shown, the nearest older post shown takes its place at
/// the ruler.
@MainActor
struct HomeRestoreTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private func source(_ page: [Event], context: [Event] = [], restore: HomeRestore) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(page, context: context, cut: false)
    source.restore(restore)
    return source
  }

  private func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

  @Test func theSavedPostIsRestoredAtItsSavedOffset() {
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let saved = HomeSavedPosition(post: page[2].id, offset: -37.5, marker: order(page[4]))
    let source = source(page, restore: HomeRestore(saved: saved, order: order(page[2])))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[2].id), offset: -37.5))
    #expect(source.pendingRestoreHolds)
  }

  /// The real relaunch path (decision 0002, UX-2): the position saved in the account's store reads back from the store
  /// file opened again, as a new process opens it, and restores the same post at the same offset. (The fixture UI test
  /// `testARelaunchRestoresTheReadingPosition` relaunches the app over such a file.)
  @Test func aPositionSavedInTheStoreReadsBackWhenTheFileIsOpenedAgain() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "home-position-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "account.sqlite").path(percentEncoded: false)
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let saved = HomeSavedPosition(post: page[2].id, offset: -37.5, marker: order(page[4]))
    do {
      let store = try GRDBStore(path: file)
      try StoredHomePosition(store: store, account: alice).saveHomePosition(saved)
    }
    let reopened = try GRDBStore(path: file)
    let read = try StoredHomePosition(store: reopened, account: alice).homePosition()
    #expect(read == saved)
    #expect(try StoredHomePosition(store: reopened, account: bob).homePosition() == nil)
    let source = source(page, restore: HomeRestore(saved: try #require(read), order: order(page[2])))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[2].id), offset: -37.5))
  }

  /// A deletion stored while the app was closed removed the saved post: the nearest older post shown takes its place,
  /// with its top at the ruler.
  @Test func aDeletedSavedPostFallsBackToTheNearestOlderPost() {
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let deletion = Fix.deletion(alice, 600, of: [page[2].id])
    let saved = HomeSavedPosition(post: page[2].id, offset: -37.5, marker: nil)
    let source = source(page, context: [deletion], restore: HomeRestore(saved: saved, order: order(page[2])))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[1].id), offset: 0))
  }

  /// The store no longer holds the saved post (retention evicted it): the newest post read gives the time, and the
  /// nearest older post shown takes its place.
  @Test func aSavedPostTheStoreLostFallsBackBelowTheNewestPostRead() {
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let lost = Fix.event(bob, 450)
    let saved = HomeSavedPosition(post: lost.id, offset: -10, marker: order(lost))
    let source = source(page, restore: HomeRestore(saved: saved, order: nil))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[3].id), offset: 0))
  }

  /// No post shown is older than the saved one: the oldest post shown takes its place. Without a time to place it by,
  /// nothing is restored.
  @Test func withNoOlderPostTheOldestShownTakesItsPlace() {
    let page = (3...5).map { Fix.event(alice, Int64($0) * 100) }
    let lost = Fix.event(bob, 50)
    let source = source(
      page, restore: HomeRestore(saved: HomeSavedPosition(post: lost.id, offset: 0, marker: nil), order: order(lost)))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[0].id), offset: 0))
    let untimed = self.source(
      page, restore: HomeRestore(saved: HomeSavedPosition(post: lost.id, offset: 0, marker: nil), order: nil))
    #expect(untimed.pendingRestore == nil)
  }

  /// The position saved is the last post the list reported as the reading position; a gap row is never saved.
  @Test func theSavedPositionIsTheLastPostReported() {
    let page = (1...3).map { Fix.event(alice, Int64($0) * 100) }
    let source = HomeTimelineSource(authors: [alice])
    source.start(page, cut: true)
    source.tick(now: 1)
    #expect(source.savedPosition == nil)
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(page[1].id), offset: -12)
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.gapRowID, offset: -3)
    #expect(source.savedPosition?.post == page[1].id && source.savedPosition?.offset == -12)
  }
}

/// The first page of a relaunch (`HomeStoreReads.firstPage(_:authors:through:)`).
struct HomeRestoringPageTests {
  let alice = TestSigner(label: "restoring-alice")

  private func store(_ seconds: ClosedRange<Int64>) -> (InMemoryStore, [Event]) {
    let events = seconds.map { alice.sign(createdAt: $0, kind: 1, content: "note \($0)") }
    var store = InMemoryStore()
    _ = store.insert(events.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    return (
      store,
      events.sorted { HomeOrder(createdAt: $0.createdAt, id: $0.id) < HomeOrder(createdAt: $1.createdAt, id: $1.id) }
    )
  }

  /// Every post down to the saved one, then a page below it.
  @Test func itReadsDownToTheSavedPostAndAPageBelow() throws {
    let (store, newestFirst) = store(1...400)
    let saved = newestFirst[250]
    let page = try HomeStoreReads.firstPage(
      store, authors: [alice.publicKey], through: HomeOrder(createdAt: saved.createdAt, id: saved.id))
    #expect(page.events.map(\.id) == newestFirst.prefix(251 + HomeStoreReads.pageLimit).map(\.id))
    #expect(page.cut)
    let near = newestFirst[340]
    let rest = try HomeStoreReads.firstPage(
      store, authors: [alice.publicKey], through: HomeOrder(createdAt: near.createdAt, id: near.id))
    #expect(rest.events.count == 400 && !rest.cut)
  }

  /// At most the row cap: a saved post further down is not read, and the page is cut.
  @Test func itStopsAtTheRowCap() throws {
    let (store, newestFirst) = store(1...120)
    let saved = newestFirst[100]
    let page = try HomeStoreReads.firstPage(
      store, authors: [alice.publicKey], through: HomeOrder(createdAt: saved.createdAt, id: saved.id), rowCap: 60)
    #expect(page.events.map(\.id) == newestFirst.prefix(60).map(\.id))
    #expect(page.cut)
  }
}
