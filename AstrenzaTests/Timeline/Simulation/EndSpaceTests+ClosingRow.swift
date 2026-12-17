import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The lists the app shows end with a row that survives a removal of the posts at their end: the gap row that closes a
/// home window whose first page was cut, and a profile list's end row (decision 0002, "Removed anchor"). When the
/// post being read and every post below it are removed and that closing row, at the removed post's top, would end at
/// or above the ruler, the nearest post above takes the ruler and the closing row follows it; with no post above, the
/// closing row takes the ruler. Either way a post or the closing row stays on screen.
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
  }

  /// A list of `shape`: thirty posts and a 72 pt post above the tall one (`postsAbove`), the tall post, as many short
  /// posts below it as put it where `fits` wants it, read at the end, then the closing row. Fails when no count fits.
  func closingSetUp(
    _ shape: ClosingList, postsAbove: Bool, mutant: CollectionTimelineMutant?,
    fits: (_ anchorOffset: CGFloat, _ closingHeight: CGFloat) -> Bool
  ) throws -> ClosingSetUp {
    let tall = Fix.event(alice, 390, content: Self.tallText)
    let above = postsAbove ? middle + [Fix.event(alice, 400)] : []
    var tried: [String] = []
    for count in 1...14 {
      let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
      let source = closingSource(shape, events: above + [tall] + below)
      let sim = ContainerSimulation(home: source, mutant: mutant)
      Self.toEnd(sim)
      let anchor = sim.controller.currentReference()
      let closing = source.rowIDs.last.flatMap { Self.height($0, in: sim) } ?? .nan
      tried.append("\(count): \(anchor?.id == HomeTimelineSource.rowID(tall.id)) at \(anchor?.offset ?? .nan)")
      if let anchor, anchor.id == HomeTimelineSource.rowID(tall.id), fits(anchor.offset, closing) {
        return ClosingSetUp(source: source, sim: sim, removed: [tall] + below)
      }
      sim.tearDown()
    }
    Issue.record("no list puts the tall post where the test needs it: \(tried)")
    throw NoListFits()
  }

  struct NoListFits: Error {}

  private func closingSource(_ shape: ClosingList, events: [Event]) -> HomeTimelineSource {
    let source: HomeTimelineSource
    switch shape {
    case .closedHome:
      source = HomeTimelineSource(authors: [alice, bob])
      source.start(events, cut: true)
    case .profile:
      source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies)
      source.start(events, cut: false)
    }
    source.tick(now: 1)
    return source
  }

  /// Deletes the set-up's removed posts and shows the deletion by the pill's tap (they wait on screen until then).
  private static func deleteAndShow(_ setUp: ClosingSetUp, alice: PublicKey) {
    let (source, sim) = (setUp.source, setUp.sim)
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([HomeFixtures.deletion(alice, 3_100, of: setUp.removed.map(\.id))]) }
    sim.idle(2)
    #expect(
      source.index(of: HomeTimelineSource.rowID(setUp.removed[0].id)) != nil,
      "the deletion did not wait while on screen")
    sim.step(userAction: true) { source.showWaitingChanges() }
  }

  /// The tall post being read, 72 pt or more above the ruler, and the posts below it are deleted: the closing row would
  /// end above the ruler at the removed post's top, so the post above takes the ruler and the closing row follows it, in
  /// the same update. The `closingRowAboveScreen` mutant leaves the closing row at the removed post's top: no row is on
  /// screen.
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

  /// The tall post being read is less far above the ruler than the closing row is tall: at the removed post's top the
  /// closing row still reaches below the ruler, so it takes that place as before, and the post above stays where it is.
  @Test(arguments: ClosingList.allCases)
  func whenTheClosingRowReachesBelowTheRulerItTakesTheRemovedPostsPlace(shape: ClosingList) throws {
    let setUp = try closingSetUp(shape, postsAbove: true, mutant: nil) { $0 < -8 && $0 + $1 > 8 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let anchor = try #require(sim.controller.currentReference())
    Self.deleteAndShow(setUp, alice: alice)
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    #expect(abs((sim.offset(of: closing) ?? .nan) - anchor.offset) <= ContainerSimulation.geometryNoise)
    sim.idle(3)
    Self.expectKept(.init(id: closing, offset: anchor.offset), in: sim, mutant: nil)
  }
}
