import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The home reading position (decision 0002, UX-2): the first page of a relaunch reads down to the saved post, the
/// source restores it at its saved offset, and when it is not shown, the nearest older post shown takes its place at
/// the ruler. The position saved in the account's store file is the app's `HomeRestoreTests`.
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

// MARK: - A fallback is never saved or read before the user acts

/// Why the saved post is not shown on a relaunch, so another post takes its place (decision 0002, "Reading position and
/// unread badge", Fallback).
enum GoneSavedPost: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// A stored deletion removed it.
  case deleted
  /// Its author is no longer followed (the store still holds it).
  case unfollowed
  /// The store no longer holds it: the read marker gives the time.
  case notStored
  /// It lies past what the first page read (the row cap): the oldest post read takes its place.
  case pastTheRead

  var testDescription: String { rawValue }
}

/// A relaunch whose saved post is not shown: the restore that takes its place (a fallback), the post it lands on, and
/// the source it was given to.
@MainActor
struct FallbackRelaunch {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)
  static let carol = Fix.key(3)
  /// Ten posts, 100 s apart, oldest first.
  static let posts = (1...10).map { Fix.event($0 % 2 == 0 ? alice : bob, Int64($0) * 100) }
  static func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

  let source: HomeTimelineSource
  let restore: HomeRestore
  /// The post the fallback lands on.
  let fallback: TimelineRowID

  var saved: HomeSavedPosition { restore.saved }

  /// `restore`: the restore to give instead (a relaunch from what an earlier source saved).
  init(_ gone: GoneSavedPost, mutant: HomeTimelineMutant? = nil, restoring given: HomeSavedPosition? = nil) {
    let posts = Self.posts
    var page = posts
    var context: [Event] = []
    let restore: HomeRestore
    let fallback: Event
    switch gone {
    case .deleted:
      context = [Fix.deletion(posts[4].pubkey, 1_100, of: [posts[4].id])]
      restore = HomeRestore(
        saved: HomeSavedPosition(post: posts[4].id, offset: -37.5, marker: Self.order(posts[8])),
        order: Self.order(posts[4]))
      fallback = posts[3]
    case .unfollowed:
      let unfollowed = Fix.event(Self.carol, 550)
      restore = HomeRestore(
        saved: HomeSavedPosition(post: unfollowed.id, offset: -37.5, marker: Self.order(posts[8])),
        order: Self.order(unfollowed))
      fallback = posts[4]
    case .notStored:
      let lost = Fix.event(Self.bob, 750)
      restore = HomeRestore(
        saved: HomeSavedPosition(post: lost.id, offset: -10, marker: Self.order(lost)), order: nil)
      fallback = posts[6]
    case .pastTheRead:
      // The first page read the newest five posts only; the saved post, and the reader's marker on it, lie below.
      page = Array(posts[5...])
      restore = HomeRestore(
        saved: HomeSavedPosition(post: posts[2].id, offset: -37.5, marker: Self.order(posts[2])),
        order: Self.order(posts[2]))
      fallback = posts[5]
    }
    let source = HomeTimelineSource(authors: [Self.alice, Self.bob], mutant: mutant)
    source.start(page.reversed(), context: context, cut: gone == .pastTheRead)
    let relaunch = given.map { HomeRestore(saved: $0, order: restore.order) } ?? restore
    source.restore(relaunch)
    source.tick(now: 1)
    self.source = source
    self.restore = relaunch
    self.fallback = HomeTimelineSource.rowID(fallback.id)
  }

  /// The container places the pending restore and reports it as the reading position, in the same call.
  func place() {
    guard let anchor = source.pendingRestore else { return }
    source.didRestore()
    source.readingAnchor = anchor
  }

  /// The posts above the saved read marker, as the badge counts them.
  var unreadAboveTheSavedMarker: Int {
    guard let marker = restore.marker else { return 0 }
    return source.rows.compactMap { source.order($0.id) }.filter { $0 < marker }.count
  }
}

extension HomeRestoreTests {
  /// The fallback takes the saved post's place at the ruler; once placed and reported, the position to save is still
  /// the one restored, and the read marker and the unread count stay where the saved marker put them.
  @Test(arguments: GoneSavedPost.allCases)
  func aFallbackIsNeitherSavedNorReadWhenItIsPlaced(gone: GoneSavedPost) throws {
    let relaunch = FallbackRelaunch(gone)
    #expect(relaunch.source.pendingRestore == TimelineAnchor(rowID: relaunch.fallback, offset: 0))
    let unread = relaunch.source.unreadCount
    relaunch.place()
    #expect(relaunch.source.savedPosition == relaunch.saved, "the fallback was saved over the position it replaces")
    #expect(relaunch.source.unread.marker == relaunch.restore.marker, "placing the fallback moved the read marker")
    #expect(relaunch.source.unreadCount == unread)
    #expect(relaunch.source.unreadCount == relaunch.unreadAboveTheSavedMarker)
  }

  /// A relaunch, and a second one, without a touch: each restores from the original position, never from the post that
  /// took its place.
  @Test(arguments: GoneSavedPost.allCases)
  func aRelaunchWithoutATouchTriesTheOriginalAgain(gone: GoneSavedPost) throws {
    let first = FallbackRelaunch(gone)
    first.place()
    let saved = try #require(first.source.savedPosition)
    let second = FallbackRelaunch(gone, restoring: saved)
    #expect(second.source.pendingRestore == TimelineAnchor(rowID: second.fallback, offset: 0))
    second.place()
    let savedAgain = try #require(second.source.savedPosition)
    let third = FallbackRelaunch(gone, restoring: savedAgain)
    third.place()
    #expect(third.source.savedPosition == first.saved, "a relaunch saved the fallback")
  }

  /// Placing a fallback that is newer than the saved marker (the saved post lay past the read) neither saves it nor
  /// reads it. The `fallbackSaved` mutant saves it; the `fallbackMarksRead` mutant moves the marker and the count.
  @Test(arguments: [nil, HomeTimelineMutant.fallbackSaved, .fallbackMarksRead])
  func aFallbackNewerThanTheMarkerStaysUnread(mutant: HomeTimelineMutant?) throws {
    let relaunch = FallbackRelaunch(.pastTheRead, mutant: mutant)
    let unread = relaunch.source.unreadCount
    try #require(unread > 0, "nothing is unread: the check proves nothing")
    relaunch.place()
    let saved = relaunch.source.savedPosition == relaunch.saved
    let read = relaunch.source.unread.marker == relaunch.restore.marker && relaunch.source.unreadCount == unread
    switch mutant {
    case .fallbackSaved: #expect(!saved, "the mutant did not save the fallback: the check proves nothing")
    case .fallbackMarksRead: #expect(!read, "the mutant did not read the fallback: the check proves nothing")
    default:
      #expect(saved, "the fallback was saved")
      #expect(read, "the fallback moved the read marker or the count")
    }
  }

  /// Only the user's touch or scroll ends the hold: the fallback is then saved at its offset and read. A removal of its
  /// row, an offset change the user did not make and a scripted scroll keep the original. The `heldClearedByAnyEnd`
  /// mutant ends the hold on every reason.
  @Test(arguments: RestoredReferenceEnd.allCases, [nil, HomeTimelineMutant.heldClearedByAnyEnd])
  func onlyTheUsersTouchOrScrollEndsTheHold(reason: RestoredReferenceEnd, mutant: HomeTimelineMutant?) throws {
    let relaunch = FallbackRelaunch(.pastTheRead, mutant: mutant)
    relaunch.place()
    relaunch.source.restoredReferenceEnded(reason)
    let fallback = try #require(relaunch.source.post(relaunch.fallback))
    if reason.isUsers || mutant != nil {
      let ended =
        relaunch.source.savedPosition == HomeSavedPosition(post: fallback.id, offset: 0, marker: fallback.order)
      if reason.isUsers {
        #expect(ended, "the user's \(reason.rawValue) did not save and read the fallback")
      } else {
        #expect(ended, "the mutant kept the hold: the check proves nothing")
      }
    } else {
      #expect(relaunch.source.savedPosition == relaunch.saved, "\(reason.rawValue) ended the hold")
      #expect(relaunch.source.unread.marker == relaunch.restore.marker)
    }
  }

  /// The badge's tap (the jump to the newest post) is the user's: the hold ends at the tap, and after the jump the
  /// newest post is saved and read.
  @Test func theBadgesTapEndsTheHold() throws {
    let relaunch = FallbackRelaunch(.deleted)
    relaunch.place()
    let source = relaunch.source
    #expect(source.savedPosition == relaunch.saved, "the fallback was saved before the tap")
    source.jumpToNewest()
    #expect(source.heldPosition == nil)
    source.tick(now: 2)
    relaunch.place()
    let top = try #require(source.rowIDs.first)
    let newest = try #require(source.post(top))
    #expect(source.savedPosition == HomeSavedPosition(post: newest.id, offset: 0, marker: newest.order))
    #expect(source.unreadCount == 0)
  }

  /// A gap row's tap is the user's: the hold ends at the tap, and the fallback is saved.
  @Test func aGapRowsTapEndsTheHold() throws {
    let posts = FallbackRelaunch.posts
    let source = HomeTimelineSource(authors: [FallbackRelaunch.alice, FallbackRelaunch.bob])
    source.gapLoadRequested = { _, _, _ in }
    let gap: ClosedRange<Int64> = 610...690
    source.showGaps([gap])
    source.start(posts.reversed(), context: [Fix.deletion(posts[4].pubkey, 1_100, of: [posts[4].id])], cut: false)
    let saved = HomeSavedPosition(post: posts[4].id, offset: -37.5, marker: order(posts[8]))
    source.restore(HomeRestore(saved: saved, order: order(posts[4])))
    source.tick(now: 1)
    let anchor = try #require(source.pendingRestore)
    source.didRestore()
    source.readingAnchor = anchor
    #expect(source.savedPosition == saved)
    let gapRow = HomeGap.rowID(lowerBound: gap.lowerBound)
    try #require(source.index(of: gapRow) != nil, "no gap row shows")
    source.loadGap(gapRow)
    #expect(source.savedPosition?.post == posts[3].id, "the gap row's tap kept the hold")
  }

  /// A rebuild while the fallback holds restores what the list shows (the fallback at the offset reported, the marker
  /// as it is), and the rebuilt list keeps the saved position the fallback stands in for.
  @Test func aRebuildPlacesTheFallbackShownAndCarriesTheHold() throws {
    let relaunch = FallbackRelaunch(.pastTheRead)
    relaunch.place()
    let shown = relaunch.source
    // An inset change moved the list since; the reference stays the fallback, now 20 pt below the ruler.
    shown.restoredReferenceEnded(.offsetChanged)
    shown.readingAnchor = TimelineAnchor(rowID: relaunch.fallback, offset: 20)
    var restore = try #require(shown.heldRebuildRestore)
    restore.keepsOffset = true
    let rebuilt = HomeTimelineSource(authors: [FallbackRelaunch.alice, FallbackRelaunch.bob])
    rebuilt.start(FallbackRelaunch.posts.reversed(), cut: false)
    rebuilt.restore(restore)
    rebuilt.takeHeldPosition(from: shown)
    rebuilt.tick(now: 1)
    #expect(rebuilt.pendingRestore == TimelineAnchor(rowID: relaunch.fallback, offset: 20))
    let anchor = try #require(rebuilt.pendingRestore)
    rebuilt.didRestore()
    rebuilt.readingAnchor = anchor
    #expect(rebuilt.savedPosition == relaunch.saved, "the rebuilt list saved the fallback")
    #expect(rebuilt.unread.marker == relaunch.restore.marker, "the rebuild moved the read marker")
  }

  /// No fallback holds after a restore of the saved post itself: the list reports it and it is saved and read as
  /// before, and a list that holds none rebuilds from the position it saves.
  @Test func aRestoredSavedPostHoldsNothing() throws {
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let saved = HomeSavedPosition(post: page[2].id, offset: -37.5, marker: order(page[2]))
    let source = source(page, restore: HomeRestore(saved: saved, order: order(page[2])))
    source.tick(now: 1)
    #expect(source.heldPosition == nil)
    let anchor = try #require(source.pendingRestore)
    source.didRestore()
    source.readingAnchor = anchor
    source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(page[3].id), offset: -5)
    #expect(source.savedPosition == HomeSavedPosition(post: page[3].id, offset: -5, marker: order(page[3])))
    #expect(source.heldRebuildRestore == nil)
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
