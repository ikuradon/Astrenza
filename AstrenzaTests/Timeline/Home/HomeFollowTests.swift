import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Following at the top of Home (spec H6, decision 0002 "Following"): once the user went to the very top, a new post
/// scrolls in, nothing stays unread and the newest post is the saved position; anywhere else, and after a launch, the
/// post being read stays where it is and the new one is unread above it.
@MainActor
@Suite(.serialized)
struct HomeFollowTests {
  typealias Fix = HomeFixtures

  static let author = Fix.key(1)

  /// Thirty posts, the newest from second 3,000; the list rests at its top as after a first launch.
  @MainActor
  final class List {
    let source: HomeTimelineSource
    let sim: ContainerSimulation
    private var second: Int64 = 3_000

    init(restoring second: Int64? = nil, firstLaunch: Bool = false) {
      let page = (1...30).map { Fix.event(HomeFollowTests.author, Int64($0) * 100) }
      source = HomeTimelineSource(authors: [HomeFollowTests.author])
      source.opensAtNewest = firstLaunch
      source.start(page, cut: false)
      if let saved = page.first(where: { $0.createdAt == second }) {
        let order = HomeOrder(createdAt: saved.createdAt, id: saved.id)
        source.restore(
          HomeRestore(saved: HomeSavedPosition(post: saved.id, offset: 0, marker: order), order: order))
      }
      sim = ContainerSimulation(home: source)
      sim.beginSetup("follow")
      sim.idle(3)
    }

    /// The finger scrolls by `distance` in small steps and lifts.
    func drag(_ distance: CGFloat) {
      sim.momentum.isTracking = true
      for _ in 0..<10 { sim.step(scroll: distance / 10) }
      sim.momentum.isTracking = false
      sim.idle(3)
    }

    /// Down the list and back up to its very top.
    func goToTheTop() {
      drag(300)
      drag(-300)
    }

    /// A post newer than every other arrives, and its tick runs.
    @discardableResult
    func arrive() -> TimelineRowID {
      second += 100
      let post = Fix.event(HomeFollowTests.author, second)
      source.receive([post])
      sim.step()
      return HomeTimelineSource.rowID(post.id)
    }

    /// The newest post is `row`, at the top of the list, with nothing unread, and it is the position saved.
    func follows(_ row: TimelineRowID) -> Bool {
      guard source.rowIDs.first == row, let offset = sim.offset(of: row) else { return false }
      let saved = source.savedPosition.map { HomeTimelineSource.rowID($0.post) }
      return abs(offset) <= ContainerSimulation.threshold && source.unreadCount == 0 && saved == row
    }
  }

  @Test func aNewPostScrollsInOnceTheUserScrolledToTheTop() {
    let list = List()
    defer { list.sim.tearDown() }
    list.goToTheTop()
    #expect(list.follows(list.arrive()))
    list.sim.idle(5)
    #expect(list.follows(list.arrive()), "the list followed one post only")
  }

  /// Rests at the top as launched, first page or restored newest post: the user did not go there.
  @Test(arguments: [nil, Int64(3_000)])
  func aLaunchAtTheTopKeepsThePost(restoring: Int64?) throws {
    let list = List(restoring: restoring)
    defer { list.sim.tearDown() }
    let top = try #require(list.source.rowIDs.first)
    list.arrive()
    list.sim.idle(3)
    #expect(abs(try #require(list.sim.offset(of: top))) <= ContainerSimulation.threshold)
    #expect(list.source.unreadCount == 1)
  }

  /// The first minute after such a launch: the relays' posts come in batch after batch, some between posts that came
  /// just before. Every one goes in above the restored post, under the top bar or beyond, and is unread.
  @Test func everyBatchAfterALaunchAtTheTopGoesInAbove() throws {
    let list = List(restoring: 3_000)
    defer { list.sim.tearDown() }
    list.sim.step(before: { EndSpaceTests.moveView(of: list.sim, down: 100) })
    let restored = try #require(list.source.rowIDs.first)
    list.source.receive([Fix.event(Self.author, 3_900)])
    list.sim.step()
    for second in stride(from: Int64(3_800), to: 3_000, by: -200) {
      let post = Fix.event(Self.author, second)
      list.source.receive([post])
      list.sim.step()
      #expect(list.source.index(of: HomeTimelineSource.rowID(post.id)) != nil, "the post of \(second) waits")
    }
    list.sim.idle(3)
    #expect(list.source.unreadCount == 5)
    #expect(abs(try #require(list.sim.offset(of: restored))) <= ContainerSimulation.threshold)
  }

  /// An account's first launch: the slower relays' posts come in above the first ones, and the newest stays on screen
  /// until the user scrolls.
  @Test func aFirstLaunchStaysAtTheNewestPostUntilTheUserScrolls() throws {
    let list = List(firstLaunch: true)
    defer { list.sim.tearDown() }
    #expect(list.follows(list.arrive()))
    list.sim.idle(5)
    #expect(list.follows(list.arrive()))
    list.drag(40)
    list.arrive()
    list.sim.idle(3)
    #expect(list.source.unreadCount == 1)
  }

  enum Leaving: CaseIterable {
    case scrollAway, background, anotherScreen, picture
  }

  @Test(arguments: Leaving.allCases)
  func leavingTheTopEndsFollowing(by way: Leaving) throws {
    let picture = HomeMedia(url: "https://example.com/a.jpg", isVideo: false)
    let list = List()
    defer { list.sim.tearDown() }
    list.goToTheTop()
    switch way {
    case .scrollAway: list.drag(40)
    case .background: list.sim.controller.appDidEnterBackground()
    case .anotherScreen: list.sim.controller.viewWillDisappear(false)
    case .picture: list.sim.controller.pictureTapped(try #require(MediaViewerItem(media: [picture], tapped: 0)))
    }
    let top = try #require(list.source.rowIDs.first)
    let before = try #require(list.sim.offset(of: top))
    list.arrive()
    list.sim.idle(3)
    #expect(abs(try #require(list.sim.offset(of: top)) - before) <= ContainerSimulation.threshold)
    #expect(list.source.unreadCount == 1)
  }

  /// A finger resting on the list keeps the post under it; once it lifts, still at the top, the posts scroll in.
  @Test func aPostWaitsWhileAFingerIsOnTheList() throws {
    let list = List()
    defer { list.sim.tearDown() }
    list.goToTheTop()
    let top = try #require(list.source.rowIDs.first)
    list.sim.momentum.isTracking = true
    list.sim.step()
    let row = list.arrive()
    #expect(abs(try #require(list.sim.offset(of: top))) <= ContainerSimulation.threshold, "moved under the finger")
    list.sim.momentum.isTracking = false
    list.sim.idle(3)
    #expect(list.follows(row))
  }

  /// A post that arrives during the fling that ends at the top is held, then scrolls in.
  @Test func aPostHeldByTheFlingToTheTopScrollsIn() throws {
    let list = List()
    defer { list.sim.tearDown() }
    list.drag(300)
    let top = try #require(list.source.rowIDs.first)
    list.sim.momentum.isDecelerating = true
    for _ in 0..<5 { list.sim.step(scroll: -60) }
    let row = list.arrive()
    #expect(list.source.index(of: row) == nil, "a momentum moved the list")
    #expect(abs(try #require(list.sim.offset(of: top))) <= ContainerSimulation.threshold)
    list.sim.momentum.isDecelerating = false
    list.sim.idle(3)
    #expect(list.follows(row))
  }

  /// The pill's tap goes to the newest post and follows from there.
  @Test func thePillsTapStartsFollowing() throws {
    let list = List(restoring: 1_500)
    defer { list.sim.tearDown() }
    #expect(list.source.unreadCount == 15)
    list.sim.controller.unreadPillTapped()
    list.sim.idle(3)
    #expect(list.follows(try #require(list.source.rowIDs.first)))
    #expect(list.follows(list.arrive()))
  }

  /// A tap on the status bar: the list scrolls to its top, or is there already.
  @Test(arguments: [true, false])
  func theStatusBarTapStartsFollowing(scrolls: Bool) {
    let list = List()
    defer { list.sim.tearDown() }
    if scrolls { list.drag(300) }
    let view = list.sim.collectionView
    #expect(list.sim.controller.scrollViewShouldScrollToTop(view))
    if scrolls {
      list.sim.step(scroll: -300)
      list.sim.controller.scrollViewDidScrollToTop(view)
    }
    list.sim.idle(3)
    #expect(list.follows(list.arrive()))
  }

  /// A pull that brings posts keeps the post the pull left (they are unread above it); one that brings nothing ends at
  /// the top, and the list follows from there.
  @Test(arguments: [true, false])
  func aPullThatEndsAtTheTopStartsFollowing(bringsPosts: Bool) async throws {
    let pulled = try await HomeRefreshTests.pull()
    let (sim, source) = (pulled.sim, pulled.source)
    defer { sim.tearDown() }
    if bringsPosts {
      try await HomeRefreshTests.land(HomeRefreshTests.newPosts(long: true), pulled, order: .rowsFirst)
    } else {
      sim.beginSetup("nothing new")
      try await HomeRefreshTests.endFetch(pulled)
      sim.step()
      sim.closeRefreshBand()
      sim.idle(3)
    }
    sim.beginSetup("a post after the pull")
    let top = try #require(sim.offset(of: pulled.top))
    let fresh = Fix.event(HomeRefreshTests.author, 3_300, content: "after the pull")
    source.receive([fresh])
    sim.idle(3)
    if bringsPosts {
      #expect(abs(try #require(sim.offset(of: pulled.top)) - top) <= ContainerSimulation.threshold)
      #expect(source.unreadCount == 3)
    } else {
      #expect(source.rowIDs.first == HomeTimelineSource.rowID(fresh.id) && source.unreadCount == 0)
      #expect(abs(try #require(sim.offset(of: HomeTimelineSource.rowID(fresh.id)))) <= ContainerSimulation.threshold)
    }
  }

  /// As in the app, UIKit scrolls the posts in: a post that arrives meanwhile waits for the scroll's end, then scrolls
  /// in too, and the list ends at the newest post.
  @Test func aPostArrivingWhileOneScrollsInFollowsIt() async throws {
    let list = List()
    defer { list.sim.tearDown() }
    list.goToTheTop()
    try #require(!UIAccessibility.isReduceMotionEnabled, "Reduce Motion is on: nothing is animated")
    list.sim.controller.followMotion = .animated
    let first = list.arrive()
    #expect(list.source.unreadCount == 0, "the pill would show while the post scrolls in")
    try #require(list.sim.controller.momentum.isClosing, "no scroll runs")
    let second = list.arrive()
    #expect(list.source.index(of: second) == nil, "a post landed under the running scroll")
    // The scroll's end as UIKit reports it: at the top.
    let view = list.sim.collectionView
    view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
    list.sim.controller.scrollViewDidEndScrollingAnimation(view)
    list.sim.controller.followMotion = .jump
    #expect(abs(try #require(list.sim.offset(of: first))) <= ContainerSimulation.threshold)
    list.sim.idle(3)
    #expect(list.follows(second))
  }
}
