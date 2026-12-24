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

/// The home reading position in the account's store (decision 0002, UX-2). The first page of a relaunch and the
/// source's restore are the package's `HomeRestoreTests`.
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

  /// How far down a timeline with posts of its own went stays with its place, and goes with it.
  @Test func theDepthOfATimelineIsKeptWithItsPlace() throws {
    let store = try GRDBStore()
    let post = Fix.event(alice, 900)
    let saved = HomeSavedPosition(post: post.id, offset: 2, marker: order(post), floor: 500)
    let position = store.position(in: "timeline-a", of: alice)
    try position.saveHomePosition(saved)
    #expect(try position.homePosition() == saved)
    #expect(try StoredHomePosition(store: store, account: alice).homePosition() == nil)
    try store.deletePlace("timeline-a", of: alice)
    try position.saveHomePosition(HomeSavedPosition(post: post.id, offset: 0))
    #expect(try position.homePosition()?.floor == nil)
  }

  /// The unread range is saved with the read marker as one read state (`saveReadState`) and the anchor in its own row,
  /// and reads back from the store file opened again. A position without a range (the jump cleared it) removes the
  /// stored range; one without a marker keeps the stored marker.
  @Test func theUnreadRangeIsSavedWithTheMarkerAndReadsBack() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "home-range-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "account.sqlite").path(percentEncoded: false)
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let range = try #require(HomeUnreadRange(upper: order(page[3]), lower: order(page[0])))
    let saved = HomeSavedPosition(post: page[3].id, offset: -12, marker: order(page[4]), unreadRange: range)
    do {
      let store = try GRDBStore(path: file)
      try StoredHomePosition(store: store, account: alice).saveHomePosition(saved)
    }
    let reopened = try GRDBStore(path: file)
    let positions = StoredHomePosition(store: reopened, account: alice)
    #expect(try positions.homePosition() == saved)
    let state = try reopened.readState(account: alice, timeline: StoredHomePosition.home)
    #expect(state.marker?.id == page[4].id)
    #expect(state.unreadRange?.upper.id == page[3].id && state.unreadRange?.lower.id == page[0].id)
    #expect(try reopened.anchor(account: alice, timeline: StoredHomePosition.home)?.eventID == page[3].id)

    let jumped = HomeSavedPosition(post: page[4].id, offset: 0, marker: order(page[4]))
    try positions.saveHomePosition(jumped)
    #expect(try positions.homePosition() == jumped)
    #expect(try reopened.readState(account: alice, timeline: StoredHomePosition.home).unreadRange == nil)

    try positions.saveHomePosition(HomeSavedPosition(post: page[2].id, offset: 5))
    #expect(try positions.homePosition() == HomeSavedPosition(post: page[2].id, offset: 5, marker: order(page[4])))
  }
}

// MARK: - A fallback in the container

/// Why the saved post is not shown on a relaunch, so the post taking its place is a fallback (decision 0002, "Reading
/// position and unread badge", Fallback).
enum FallbackCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// A stored deletion removed it.
  case deleted
  /// Its author is no longer followed (the store still holds it).
  case unfollowed
  /// The store no longer holds it: the read marker gives the time.
  case notStored
  /// It lies past what the first page read (the row cap): the oldest post read takes its place, the end row below it.
  case pastTheRead

  var testDescription: String { rawValue }
}

/// A relaunch whose saved post is not shown, in the frame-stepped container: thirty posts by alice and bob, 100 s apart,
/// of several heights.
@MainActor
struct ContainerFallback {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)
  static let carol = Fix.key(3)
  /// Oldest first.
  static let posts = (1...30).map {
    Fix.event(
      $0 % 2 == 0 ? alice : bob, Int64($0) * 100,
      content: "post \($0) " + String(repeating: "word ", count: 4 + ($0 * 7) % 40))
  }
  static func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

  let source: HomeTimelineSource
  let sim: ContainerSimulation
  let saved: HomeSavedPosition
  let marker: HomeOrder?
  /// The post the fallback lands on, and the one below it.
  let fallback: TimelineRowID
  let below: TimelineRowID?

  init(_ gone: FallbackCase, mutant: HomeTimelineMutant? = nil, listFirst: Bool = false) {
    let posts = Self.posts
    var page = posts
    var context: [Event] = []
    let restore: HomeRestore
    var fallback = 14
    switch gone {
    case .deleted:
      context = [Fix.deletion(posts[15].pubkey, 3_100, of: [posts[15].id])]
      restore = HomeRestore(
        saved: HomeSavedPosition(post: posts[15].id, offset: -37.5, marker: Self.order(posts[19])),
        order: Self.order(posts[15]))
    case .unfollowed:
      let unfollowed = Fix.event(Self.carol, 1_550)
      restore = HomeRestore(
        saved: HomeSavedPosition(post: unfollowed.id, offset: -37.5, marker: Self.order(posts[19])),
        order: Self.order(unfollowed))
    case .notStored:
      let lost = Fix.event(Self.bob, 1_550)
      restore = HomeRestore(saved: HomeSavedPosition(post: lost.id, offset: -10, marker: Self.order(lost)), order: nil)
    case .pastTheRead:
      page = Array(posts[18...])
      fallback = 18
      restore = HomeRestore(
        saved: HomeSavedPosition(post: posts[5].id, offset: -37.5, marker: Self.order(posts[5])),
        order: Self.order(posts[5]))
    }
    let source = HomeTimelineSource(authors: [Self.alice, Self.bob], mutant: mutant)
    source.start(page.reversed(), context: context, cut: gone == .pastTheRead)
    source.restore(restore)
    self.source = source
    saved = restore.saved
    marker = restore.marker
    self.fallback = HomeTimelineSource.rowID(posts[fallback].id)
    below = fallback > 0 && gone != .pastTheRead ? HomeTimelineSource.rowID(posts[fallback - 1].id) : nil
    sim = ContainerSimulation(home: source, listFirst: listFirst)
  }

  /// The posts above the saved read marker, as the badge counts them.
  var unreadAboveTheMarker: Int {
    guard let marker else { return 0 }
    return source.rowIDs.compactMap { source.post($0)?.order }.filter { $0 < marker }.count
  }

  /// The original position is saved, and the read marker is the saved one.
  var holdsTheOriginal: Bool { source.savedPosition == saved && source.unread.marker == marker }

  /// The position saved is the reading position the list reports now.
  var savesTheReadingPosition: Bool {
    guard let anchor = source.readingAnchor, let saved = source.savedPosition else { return false }
    return HomeTimelineSource.rowID(saved.post) == anchor.rowID && abs(saved.offset - Double(anchor.offset)) < 0.01
  }
}

/// How the list moves after the fallback landed, and whether that is the user's.
enum FallbackMotion: String, CaseIterable, Sendable, CustomTestStringConvertible {
  /// An inset change (the bars, the keyboard): the offset changes with no finger and no momentum.
  case insetChange
  /// The user taps the status bar and the list scrolls to its top, animated, with no finger and no momentum.
  case scrollToTop
  /// A finger drags the list.
  case drag
  /// A momentum moves the list.
  case fling
  /// A finger rests on the list without moving it.
  case touch

  var testDescription: String { rawValue }
  var isUsers: Bool { self != .insetChange }

  @MainActor func run(on sim: ContainerSimulation) {
    switch self {
    case .insetChange:
      sim.step(scroll: 30)
    case .scrollToTop:
      _ = sim.controller.scrollViewShouldScrollToTop(sim.collectionView)
      sim.step(scroll: -sim.collectionView.contentOffset.y - sim.collectionView.adjustedContentInset.top)
    case .drag:
      sim.momentum.isTracking = true
      sim.step(scroll: 30)
      sim.momentum.isTracking = false
    case .fling:
      sim.momentum.isDecelerating = true
      sim.step(scroll: 30)
      sim.momentum.isDecelerating = false
    case .touch:
      sim.momentum.isTracking = true
      sim.step()
      sim.momentum.isTracking = false
    }
    sim.idle(2)
  }
}

extension HomeRestoreTests {
  /// The fallback lands at the ruler within 1 pt before the first frame (with the end space it needs when the end row is
  /// right below it), whether the list is built before the source's first tick or after it; until the user acts, the
  /// saved position stays the original and the read marker and the unread count the saved ones, through frames that
  /// change nothing. A touch then saves the fallback at its offset.
  @Test(arguments: FallbackCase.allCases, [false, true])
  func aFallbackLandsExactlyAndIsNeitherSavedNorReadBeforeATouch(gone: FallbackCase, listFirst: Bool) throws {
    let fallback = ContainerFallback(gone, listFirst: listFirst)
    let sim = fallback.sim
    defer { sim.tearDown() }
    let offset = try #require(sim.offset(of: fallback.fallback), "the fallback does not show")
    #expect(abs(offset) <= ContainerSimulation.threshold, "the fallback landed at \(offset)")
    #expect(sim.controller.restoredReference?.id == fallback.fallback)
    #expect(fallback.source.readingAnchor?.rowID == fallback.fallback)
    #expect(fallback.holdsTheOriginal, "placing the fallback saved or read it")
    #expect(fallback.source.unreadCount == fallback.unreadAboveTheMarker)
    sim.idle(30)
    #expect(abs((sim.offset(of: fallback.fallback) ?? .infinity) - offset) <= ContainerSimulation.threshold)
    #expect(fallback.holdsTheOriginal, "frames without a user's action saved or read the fallback")
    FallbackMotion.touch.run(on: sim)
    #expect(fallback.source.heldPosition == nil, "a touch kept the hold")
    #expect(fallback.savesTheReadingPosition, "a touch did not save the fallback")
  }

  /// Every way the user moves the list ends the hold, and the reading position is saved from then on; an inset change,
  /// which moves the list with no finger and no momentum, ends the container's restored reference but keeps the
  /// original. The `heldClearedByAnyEnd` mutant ends the hold at the inset change.
  @Test(arguments: [
    (FallbackMotion.insetChange, nil), (.insetChange, HomeTimelineMutant.heldClearedByAnyEnd), (.scrollToTop, nil),
    (.drag, nil), (.fling, nil), (.touch, nil),
  ])
  func onlyTheUsersMotionEndsTheHold(motion: FallbackMotion, mutant: HomeTimelineMutant?) throws {
    let fallback = ContainerFallback(.deleted, mutant: mutant)
    let sim = fallback.sim
    defer { sim.tearDown() }
    try #require(fallback.holdsTheOriginal, "the fallback was saved before the motion")
    motion.run(on: sim)
    if motion != .touch { #expect(sim.controller.restoredReference == nil, "the restored row still holds") }
    if motion.isUsers {
      #expect(fallback.savesTheReadingPosition, "the user's \(motion.rawValue) did not end the hold")
    } else if mutant != nil {
      #expect(!fallback.holdsTheOriginal, "the mutant kept the hold: the check proves nothing")
    } else {
      #expect(fallback.holdsTheOriginal, "an inset change ended the hold")
      // The user's touch after it still ends it.
      FallbackMotion.touch.run(on: sim)
      #expect(fallback.savesTheReadingPosition, "a touch after the inset change did not end the hold")
    }
  }

  /// The fallback's own post is deleted while it holds, and the pill's tap shows the removal: the post below takes its
  /// place at the ruler (the removed-anchor rule), and the original stays the saved position. The
  /// `heldClearedByAnyEnd` mutant saves the post that took its place.
  @Test(arguments: [nil, HomeTimelineMutant.heldClearedByAnyEnd])
  func aRemovedFallbackMovesToThePostBelowAndKeepsTheOriginal(mutant: HomeTimelineMutant?) throws {
    let fallback = ContainerFallback(.deleted, mutant: mutant)
    let sim = fallback.sim
    defer { sim.tearDown() }
    let below = try #require(fallback.below)
    let post = try #require(fallback.source.post(fallback.fallback))
    fallback.source.receive([Fix.deletion(post.author, 3_200, of: [post.id])])
    sim.step()
    try #require(fallback.source.index(of: fallback.fallback) != nil, "the removal did not wait on screen")
    sim.step(userAction: true) { fallback.source.showWaitingChanges() }
    sim.idle(2)
    #expect(fallback.source.index(of: fallback.fallback) == nil, "the fallback's row stayed")
    let offset = try #require(sim.offset(of: below))
    #expect(abs(offset) <= ContainerSimulation.threshold, "the post below landed at \(offset)")
    #expect(fallback.source.readingAnchor?.rowID == below)
    if mutant == nil {
      #expect(fallback.holdsTheOriginal, "the removal ended the hold")
    } else {
      #expect(!fallback.holdsTheOriginal, "the mutant kept the hold: the check proves nothing")
    }
  }
}
