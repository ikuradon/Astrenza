import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Home's end in the container (decision 0002, "End slices"): older posts load as the reader comes near, and what lands
/// at the end moves no post on screen (TL-1).
@MainActor
struct HomeEndContainerTests {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let newest: Int64 = 1_000_000

  static func posts(_ numbers: Range<Int64>) -> [Event] { numbers.map { Fix.event(alice, newest - 10 * $0) } }

  /// Home over 60 stored posts, 20 of them shown, whose store reads the test answers.
  @MainActor
  final class List {
    let source = HomeTimelineSource(authors: [HomeEndContainerTests.alice])
    private(set) var reads: [HomeOlderRequest] = []

    init(shown: [Event], gaps: [ClosedRange<Int64>] = []) {
      source.loadsOlderPosts(read: { [weak self] in self?.reads.append($0) }, ask: { _ in })
      source.showGaps(gaps)
      source.start(
        HomeStoreWindow(
          read: HomeWindowRead(newest: shown, tailUnloaded: !shown.isEmpty), place: shown.first?.createdAt))
    }

    func answer(_ page: [Event], reachedEnd: Bool) throws {
      let request = try #require(reads.last)
      source.olderLoaded(HomeOlderPage(events: page, context: [], reachedEnd: reachedEnd), for: request)
    }
  }

  /// Scrolls until the last row's end is at the bottom of the screen.
  private func scrollToEnd(_ sim: ContainerSimulation) {
    sim.beginSetup("scroll")
    for _ in 0..<40 {
      let end = sim.controller.maximumOffsetY(contentHeight: sim.controller.layout.contentHeight)
      let delta = (end - sim.collectionView.contentOffset.y).rounded(.down)
      if delta < 1 { return }
      sim.step(scroll: min(delta, 400))
    }
  }

  @Test func theNextPageIsReadTwoScreensBeforeTheEnd() throws {
    let list = List(shown: Self.posts(0..<40))
    let sim = ContainerSimulation(home: list.source)
    defer { sim.tearDown() }
    sim.idle(5)
    let end = HomeTimelineSource.gapRowID
    try #require(try #require(sim.controller.screens(to: end)) > 3, "the list is too short to be far from its end")
    #expect(list.reads.isEmpty)
    var steps = 0
    while list.reads.isEmpty, steps < 200 {
      sim.step(scroll: 40)
      steps += 1
    }
    let left = try #require(sim.controller.screens(to: end))
    #expect(left <= 2 && left > 1.8, "read \(left) screens before the end")
  }

  /// The end row, and a gap row above it, on screen: the page lands above both, and no post on screen moves.
  @Test(arguments: [false, true])
  func aPageThatLandsOnScreenMovesNoPost(besideAGap: Bool) throws {
    let shown = Self.posts(0..<20)
    let gap: ClosedRange<Int64> = (Self.newest - 5_000)...(Self.newest - 185)
    let list = List(shown: shown, gaps: besideAGap ? [gap] : [])
    let sim = ContainerSimulation(home: list.source)
    defer { sim.tearDown() }
    sim.idle(2)
    scrollToEnd(sim)
    sim.idle(2)
    let rows = sim.visibleRows().map(\.rowID)
    try #require(rows.contains(HomeTimelineSource.gapRowID), "the end row is not on screen")
    try #require(rows.contains { HomeGap.lowerBound(of: $0) != nil } == besideAGap)
    let before = rows.filter { list.source.post($0) != nil }.map { ($0, sim.offset(of: $0)) }
    try #require(!before.isEmpty)
    sim.begin("page", moving: false)
    let page = Self.posts(20..<40)
    try list.answer(page, reachedEnd: true)
    sim.idle(3)
    #expect(list.source.rowIDs.contains(HomeTimelineSource.rowID(page[0].id)))
    for (row, offset) in before {
      let moved = try #require(sim.offset(of: row)) - (try #require(offset))
      #expect(abs(moved) <= ContainerSimulation.threshold, "\(row.rawValue) moved \(moved) pt")
    }
  }

  /// A new account's Home shows only its end row until the first posts are stored: they open at the top, not above the
  /// screen.
  @Test func theFirstPostsOfAnEmptyHomeOpenAtTheTop() throws {
    let list = List(shown: [])
    let sim = ContainerSimulation(home: list.source)
    defer { sim.tearDown() }
    sim.idle(2)
    let end = HomeTimelineSource.gapRowID
    try #require(list.source.rowIDs == [end])
    let top = try #require(sim.offset(of: end))
    let posts = Self.posts(0..<30)
    list.source.receive(posts)
    sim.idle(2)
    let first = try #require(list.source.rowIDs.first)
    #expect(first == HomeTimelineSource.rowID(posts[0].id))
    #expect(try #require(sim.offset(of: first)) == top)
  }
}
