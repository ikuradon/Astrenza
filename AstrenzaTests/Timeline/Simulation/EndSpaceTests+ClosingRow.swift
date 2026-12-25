import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The lists the app shows end with a row that survives a removal of the posts at their end: the gap row that closes a
/// home window whose first page was cut, and a profile list's end row (decision 0002, "Removed anchor"). When the
/// post being read and every post below it are removed, the nearest post above takes the ruler and the closing row
/// follows it; with no post above, the closing row takes the ruler. Either way a post, else the closing row, stays on
/// screen. The boundary and the band where the closing row would still reach below the ruler are in
/// `EndSpaceTests+Band.swift`.
extension EndSpaceTests {
  /// A list shape the app shows that ends with a closing row.
  enum ClosingList: String, CaseIterable, Sendable {
    /// A home list whose first page was cut: its window closes with a gap row.
    case closedHome
    /// A profile list: its header, the author's posts, its end row.
    case profile
  }

  /// One post the user reads at the end of a list.
  struct ClosingSetUp {
    let source: HomeTimelineSource
    let sim: ContainerSimulation
    /// The tall post being read and the posts below it, to delete.
    let removed: [Event]
    /// Every post the list was made of.
    let events: [Event]

    /// The tall post's row.
    var tall: TimelineRowID { HomeTimelineSource.rowID(removed[0].id) }
  }

  /// A list of `shape`: thirty posts and a short post above the tall one (`postsAbove`), the tall post, as many short
  /// posts below it as put it where `fits` wants it, read at the end, then the closing row. Fails when no count fits.
  func closingSetUp(
    _ shape: ClosingList, postsAbove: Bool, mutant: CollectionTimelineMutant?,
    fits: (_ anchorOffset: CGFloat, _ closingHeight: CGFloat) -> Bool
  ) throws -> ClosingSetUp {
    try endSetUp(postsAbove: postsAbove, mutant: mutant, fits: fits) { closingSource(shape, events: $0) }
  }

  /// The same over the list `make` builds from the posts; `fits` gets the last row's height. `placed`: places the list
  /// once it fits, and whether the placement is the one the test needs; else the next count is tried, then with posts
  /// above, up to five newer posts at the top (they move the content coordinates, and so their float noise).
  /// `lastAbove`: the post right above the tall one, instead of a short text post.
  func endSetUp(
    postsAbove: Bool, lastAbove: Event? = nil, mutant: CollectionTimelineMutant?,
    fits: (_ anchorOffset: CGFloat, _ lastHeight: CGFloat) -> Bool,
    placed: (ClosingSetUp) -> Bool = { _ in true },
    make: ([Event]) -> HomeTimelineSource
  ) throws -> ClosingSetUp {
    let tall = Fix.event(alice, 390, content: Self.tallText)
    let above = postsAbove ? middle + [lastAbove ?? Fix.event(alice, 400)] : []
    var tried: [String] = []
    for extra in 0..<(postsAbove ? 6 : 1) {
      let top = (0..<extra).map { Fix.event(alice, 3_200 - 10 * Int64($0)) }
      for count in 1...14 {
        let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
        let events = top + above + [tall] + below
        let source = make(events)
        let sim = ContainerSimulation(home: source, mutant: mutant)
        Self.toEnd(sim)
        let anchor = sim.controller.currentReference()
        let last = source.rowIDs.last.flatMap { Self.height($0, in: sim) } ?? .nan
        tried.append(
          "\(extra)/\(count): \(anchor?.id == HomeTimelineSource.rowID(tall.id)) at \(anchor?.offset ?? .nan)")
        if let anchor, anchor.id == HomeTimelineSource.rowID(tall.id), fits(anchor.offset, last) {
          let setUp = ClosingSetUp(source: source, sim: sim, removed: [tall] + below, events: events)
          if placed(setUp) { return setUp }
          tried[tried.count - 1] += " not placed"
        }
        sim.tearDown()
      }
    }
    Issue.record("no list puts the tall post where the test needs it: \(tried)")
    throw NoListFits()
  }

  struct NoListFits: Error {}

  /// A list of `shape` over `events`; `gap`: a gap the sync reports, shown as a row at its oldest end.
  func closingSource(_ shape: ClosingList, events: [Event], gap: ClosedRange<Int64>? = nil) -> HomeTimelineSource {
    let source: HomeTimelineSource
    switch shape {
    case .closedHome:
      source = HomeTimelineSource(authors: [alice, bob])
      if let gap { source.showGaps([gap]) }
      source.start(events, cut: true)
    case .profile:
      source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies)
      if let gap { source.showGaps([gap]) }
      source.start(events, cut: false)
    }
    source.tick(now: 1)
    return source
  }

  /// Deletes `events` (the set-up's removed posts by default) and shows the deletion by the pill's tap (they wait on
  /// screen until then).
  static func deleteAndShow(_ setUp: ClosingSetUp, alice: PublicKey, events: [Event]? = nil) {
    let (source, sim) = (setUp.source, setUp.sim)
    let deleted = events ?? setUp.removed
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([HomeFixtures.deletion(alice, 3_100, of: deleted.map(\.id))]) }
    sim.idle(2)
    #expect(
      source.index(of: HomeTimelineSource.rowID(deleted[0].id)) != nil,
      "the deletion did not wait while on screen")
    sim.step(userAction: true) { source.showWaitingChanges() }
  }

  /// The tall post being read, further above the ruler than the closing row is high, and the posts below it are deleted:
  /// the closing row would end above the ruler at the removed post's top, so the post above takes the ruler and the
  /// closing row follows it, in the same update. The `closingRowAboveScreen` mutant leaves the closing row at the
  /// removed post's top: no row is on screen.
  @Test(arguments: ClosingList.allCases, [nil, CollectionTimelineMutant.closingRowAboveScreen])
  func removingThePostsAtTheEndKeepsThePostAboveOnScreen(
    shape: ClosingList, mutant: CollectionTimelineMutant?
  ) throws {
    let setUp = try closingSetUp(shape, postsAbove: true, mutant: mutant) { $0 + $1 < -8 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let removedTop = try #require(source.index(of: HomeTimelineSource.rowID(setUp.removed[0].id)))
    let above = source.rowIDs[removedTop - 1]
    Self.deleteAndShow(setUp, alice: alice)
    #expect(source.rowIDs.suffix(2) == [above, closing], "\(source.rowIDs.suffix(3).map(\.rawValue))")
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    guard mutant == nil else {
      #expect(sim.visibleRows().isEmpty, "the mutant left a row on screen: \(sim.state())")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved || $0.kind == .anchorLost },
        "\(sim.violations.map(\.description))")
      return
    }
    #expect(abs((sim.offset(of: above) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    let visible = sim.visibleRows().map(\.rowID)
    #expect(visible.contains(above) && visible.contains(closing), "\(sim.state())")
    sim.idle(3)
    Self.expectKept(.init(id: above, offset: 0), in: sim, mutant: nil)
  }

  /// The same with no post above the tall one (a profile's header is no post): the closing row takes the ruler.
  @Test(arguments: ClosingList.allCases, [nil, CollectionTimelineMutant.closingRowAboveScreen])
  func withNoPostAboveTheClosingRowTakesTheRuler(shape: ClosingList, mutant: CollectionTimelineMutant?) throws {
    let setUp = try closingSetUp(shape, postsAbove: false, mutant: mutant) { $0 + $1 < -8 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    Self.deleteAndShow(setUp, alice: alice)
    #expect(!source.rowIDs.contains { source.row($0)?.content.isPost == true }, "a post is left")
    guard mutant == nil else {
      #expect(!sim.visibleRows().contains { $0.rowID == closing }, "the mutant left the closing row on screen")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved || $0.kind == .anchorLost },
        "\(sim.violations.map(\.description))")
      return
    }
    #expect(abs((sim.offset(of: closing) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    sim.idle(3)
    // Not `expectKept`: with no row above the closing row (a home window with no post left), the list rests at its top
    // and needs no end space.
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: closing) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    let controller = sim.controller
    #expect(
      sim.collectionView.contentOffset.y <= controller.maximumOffsetY(contentHeight: controller.layout.contentHeight))
    #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight)
    #expect(shape == .closedHome || controller.layout.endSpace > 0, "no end space under the profile's header")
  }
}
