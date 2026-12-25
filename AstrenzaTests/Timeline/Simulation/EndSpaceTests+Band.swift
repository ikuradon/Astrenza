import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A removal at the end of a list keeps a post on screen wherever one is left (decision 0002, "Removed anchor"), also
/// where the rows left below would still reach below the ruler at the removed post's top, and at the boundary where
/// they would end at it. The list is backed up from its end until the post being read is where the test needs it, read
/// from the live layout; "at the ruler" allows the picker's tolerance, since content coordinates carry float noise.
extension EndSpaceTests {
  /// How far the removed post's top is above the ruler, in the band where the closing row at that place would still
  /// reach below the ruler.
  enum BandDepth: String, CaseIterable, Sendable {
    /// One pixel less than the closing row's height.
    case onePixelInside
    /// Half the closing row's height.
    case middle
    case fivePoints
    case onePoint
    /// At the ruler: the post above ends at the ruler.
    case atTheRuler

    func offset(closing: CGFloat) -> CGFloat {
      switch self {
      case .onePixelInside: -closing + 1.0 / 3
      case .middle: -closing / 2
      case .fivePoints: -5
      case .onePoint: -1
      case .atTheRuler: 0
      }
    }
  }

  /// Scrolls back from the end until the tall post's top is `offset` from the ruler, read from the live layout, and
  /// checks that it is still the post being read there and that the offset stays inside the content (no pull).
  static func place(_ setUp: ClosingSetUp, at offset: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
    let sim = setUp.sim
    sim.beginSetup("back up")
    for _ in 0..<4 {
      guard let now = sim.controller.currentReference(), now.id == setUp.tall else { break }
      let delta = now.offset - offset
      if abs(delta) < 1e-9 { break }
      sim.step(scroll: delta)
    }
    sim.idle(2)
    let anchor = sim.controller.currentReference()
    let controller = sim.controller
    #expect(anchor?.id == setUp.tall, "the tall post is not read: \(sim.state())", sourceLocation: sourceLocation)
    #expect(
      abs((anchor?.offset ?? .nan) - offset) < 1e-9, "the tall post is not at \(offset): \(sim.state())",
      sourceLocation: sourceLocation)
    // At the very end the two sides differ by the float noise of content coordinates.
    let end = controller.maximumOffsetY(contentHeight: controller.layout.contentHeight)
    #expect(
      sim.collectionView.contentOffset.y <= end + ContainerSimulation.geometryNoise,
      "placed past the end: \(sim.state())", sourceLocation: sourceLocation)
  }

  /// Whether the tall post, being read at the end of its list, gets to `offset` by scrolling back up.
  static func canPlace(_ setUp: ClosingSetUp, at offset: CGFloat) -> Bool {
    setUp.sim.controller.currentReference().map { $0.id == setUp.tall && $0.offset < offset } ?? false
  }

  /// Places the tall post where the rows `left` would end at the ruler at its top, by their heights in the live layout
  /// (UIKit keeps the offset on the pixel grid), and whether they then end below the ruler by the float noise of content
  /// coordinates: not visible, and the side a comparison with zero gets wrong. A list whose end keeps the tall post
  /// lower than that is not placed: it would have to be pulled past its end.
  static func placeAtTheBoundary(_ setUp: ClosingSetUp, left: [TimelineRowID]) -> Bool {
    let heights = left.compactMap { height($0, in: setUp.sim) }
    guard heights.count == left.count else { return false }
    let total = heights.reduce(CGFloat(0), +)
    guard canPlace(setUp, at: -total) else { return false }
    place(setUp, at: -total)
    guard let anchor = setUp.sim.controller.currentReference(), anchor.id == setUp.tall else { return false }
    let end = anchor.offset + total
    return end > 0 && end <= CGFloat(ProbeViewport.visibilityTolerance)
  }

  /// After the removal the post `above` is at the ruler with `below` (if any) under it, both on screen; with the mutant it is
  /// off screen and the anchor check fails.
  static func expectPostAboveAtTheRuler(
    _ above: TimelineRowID, below: TimelineRowID?, in sim: ContainerSimulation, mutant: CollectionTimelineMutant?,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(sim.anchorRemovals == 1, "the anchored row was not removed", sourceLocation: sourceLocation)
    guard mutant == nil else {
      #expect(
        !sim.visibleRows().contains { $0.rowID == above }, "the mutant left the post above on screen",
        sourceLocation: sourceLocation)
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved || $0.kind == .anchorLost },
        "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
      return
    }
    #expect(
      abs((sim.offset(of: above) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())",
      sourceLocation: sourceLocation)
    let visible = sim.visibleRows().map(\.rowID)
    #expect(
      visible.contains(above) && below.map(visible.contains) != false, "\(sim.state())", sourceLocation: sourceLocation)
    sim.idle(3)
    expectKept(.init(id: above, offset: 0), in: sim, mutant: nil, sourceLocation: sourceLocation)
  }

  /// The closing row would end at the ruler at the removed post's top, below it by float noise, where it is not
  /// visible: the post above takes the ruler.
  @Test(arguments: ClosingList.allCases)
  func atTheBoundaryThePostAboveTakesTheRuler(shape: ClosingList) throws {
    let setUp = try endSetUp(
      postsAbove: true, mutant: nil, fits: { $0 + $1 < -8 },
      placed: { Self.placeAtTheBoundary($0, left: Array($0.source.rowIDs.suffix(1))) },
      make: { closingSource(shape, events: $0) })
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let above = try #require(source.index(of: setUp.tall).map { source.rowIDs[$0 - 1] })
    Self.deleteAndShow(setUp, alice: alice)
    Self.expectPostAboveAtTheRuler(above, below: closing, in: sim, mutant: nil)
  }

  /// The same where a post is left below the removed ones: the last short post and the closing row would end at the
  /// ruler at the removed post's top, below it by float noise.
  @Test(arguments: ClosingList.allCases)
  func atTheBoundaryWithAPostLeftThePostAboveTakesTheRuler(shape: ClosingList) throws {
    let setUp = try endSetUp(
      postsAbove: true, mutant: nil, fits: { $0 + $1 < -8 },
      placed: { Self.placeAtTheBoundary($0, left: Array($0.source.rowIDs.suffix(2))) },
      make: { closingSource(shape, events: $0) })
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let kept = try HomeTimelineSource.rowID(#require(setUp.removed.last).id)
    let above = try #require(source.index(of: setUp.tall).map { source.rowIDs[$0 - 1] })
    Self.deleteAndShow(setUp, alice: alice, events: setUp.removed.dropLast())
    #expect(source.rowIDs.suffix(3) == [above, kept, closing], "\(source.rowIDs.suffix(3).map(\.rawValue))")
    Self.expectPostAboveAtTheRuler(above, below: kept, in: sim, mutant: nil)
  }

  /// An open home window ends with its oldest post: with no row left below, the post above, which would end at the
  /// ruler at the removed post's top, below it by float noise, takes the ruler.
  @Test func atTheBoundaryWithNoRowLeftThePostAboveTakesTheRuler() throws {
    let setUp = try endSetUp(
      postsAbove: true, mutant: nil, fits: { offset, _ in offset < 0 },
      placed: { setUp in
        let above = setUp.source.index(of: setUp.tall).map { setUp.source.rowIDs[$0 - 1] }
        return Self.placeAtTheBoundary(setUp, left: above.map { [$0] } ?? [])
      }, make: { openSource($0) })
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let above = try #require(source.index(of: setUp.tall).map { source.rowIDs[$0 - 1] })
    Self.deleteAndShow(setUp, alice: alice)
    #expect(source.rowIDs.last == above, "\(source.rowIDs.suffix(2).map(\.rawValue))")
    Self.expectPostAboveAtTheRuler(above, below: nil, in: sim, mutant: nil)
  }

  /// In the band the closing row at the removed post's top would show a sliver of itself and no post: the post above
  /// takes the ruler and the closing row follows it. The `closingRowInBand` mutant leaves the closing row at the removed
  /// post's top, with the post above off screen.
  @Test(arguments: ClosingList.allCases, BandDepth.allCases)
  func inTheBandThePostAboveTakesTheRuler(shape: ClosingList, depth: BandDepth) throws {
    for mutant in [nil, CollectionTimelineMutant.closingRowInBand] {
      let setUp = try closingSetUp(shape, postsAbove: true, mutant: mutant) { $0 + $1 < -8 }
      let (source, sim) = (setUp.source, setUp.sim)
      defer { sim.tearDown() }
      let closing = try #require(source.rowIDs.last)
      let above = try #require(source.index(of: setUp.tall).map { source.rowIDs[$0 - 1] })
      let height = try #require(Self.height(closing, in: sim))
      Self.place(setUp, at: depth.offset(closing: height))
      Self.deleteAndShow(setUp, alice: alice)
      #expect(source.rowIDs.suffix(2) == [above, closing], "\(source.rowIDs.suffix(3).map(\.rawValue))")
      Self.expectPostAboveAtTheRuler(above, below: closing, in: sim, mutant: mutant)
    }
  }

  /// In the band with no post above (a profile's header is no post), the closing row takes the ruler.
  @Test(arguments: ClosingList.allCases, [nil, CollectionTimelineMutant.closingRowInBand])
  func inTheBandWithNoPostAboveTheClosingRowTakesTheRuler(
    shape: ClosingList, mutant: CollectionTimelineMutant?
  ) throws {
    let setUp = try closingSetUp(shape, postsAbove: false, mutant: mutant) { $0 + $1 < -8 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let height = try #require(Self.height(closing, in: sim))
    Self.place(setUp, at: BandDepth.middle.offset(closing: height))
    Self.deleteAndShow(setUp, alice: alice)
    #expect(!source.rowIDs.contains { source.row($0)?.content.isPost == true }, "a post is left")
    #expect(sim.anchorRemovals == 1, "the anchored row was not removed")
    guard mutant == nil else {
      #expect(abs((sim.offset(of: closing) ?? .nan) + height / 2) <= ContainerSimulation.geometryNoise)
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      return
    }
    #expect(abs((sim.offset(of: closing) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    sim.idle(3)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: closing) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    let controller = sim.controller
    #expect(
      sim.collectionView.contentOffset.y <= controller.maximumOffsetY(contentHeight: controller.layout.contentHeight))
    #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight)
  }

  /// Unchanged where a post is left below: in the band, only the post being read is removed, and the next post takes
  /// its top, reaching below the ruler.
  @Test(arguments: ClosingList.allCases, [BandDepth.middle, .onePoint])
  func inTheBandAPostLeftBelowTakesTheRemovedPostsPlace(shape: ClosingList, depth: BandDepth) throws {
    let setUp = try closingSetUp(shape, postsAbove: true, mutant: nil) { $0 + $1 < -8 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    let next = try HomeTimelineSource.rowID(#require(setUp.removed.dropFirst().first).id)
    let height = try #require(Self.height(closing, in: sim))
    let offset = depth.offset(closing: height)
    Self.place(setUp, at: offset)
    Self.deleteAndShow(setUp, alice: alice, events: [setUp.removed[0]])
    #expect(sim.anchorRemovals == 1, "the anchored row was not removed")
    #expect(abs((sim.offset(of: next) ?? .nan) - offset) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    sim.idle(3)
    Self.expectKept(.init(id: next, offset: offset), in: sim, mutant: nil)
  }

  /// An open home window with a gap row right above the post being read: with every post below removed, no row is left
  /// below, and the gap row at the removed post's top would show itself and no post. The post above the gap row takes
  /// the ruler and the gap row follows it. The `closingRowInBand` mutant leaves the gap row in the removed post's place.
  @Test(arguments: [nil, CollectionTimelineMutant.closingRowInBand], [BandDepth.middle, .atTheRuler])
  func aGapRowLeftAtTheEndFollowsThePostAboveIt(mutant: CollectionTimelineMutant?, depth: BandDepth) throws {
    let setUp = try endSetUp(
      postsAbove: true, mutant: mutant, fits: { offset, _ in offset < -80 }, make: { openSource($0, gap: 391...399) })
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let gap = HomeGap.rowID(lowerBound: 391)
    let index = try #require(source.index(of: setUp.tall))
    #expect(source.rowIDs[index - 1] == gap, "\(source.rowIDs[(index - 2)...].prefix(3).map(\.rawValue))")
    let above = source.rowIDs[index - 2]
    let height = try #require(Self.height(gap, in: sim))
    Self.place(setUp, at: depth.offset(closing: height))
    Self.deleteAndShow(setUp, alice: alice)
    #expect(source.rowIDs.suffix(2) == [above, gap], "\(source.rowIDs.suffix(3).map(\.rawValue))")
    Self.expectPostAboveAtTheRuler(above, below: gap, in: sim, mutant: mutant)
  }

  /// A gap row stands between the post above and the post being read, the ruler in its lower half (`shown`: the part
  /// of it on screen, on the pixel grid): R6 reads the post below it, whose top is below the ruler.
  func gapRowBetweenSetUp(
    _ shape: ClosingList, shown: CGFloat, mutant: CollectionTimelineMutant?
  ) throws -> GapRowBetween {
    let setUp = try endSetUp(
      postsAbove: true, mutant: mutant, fits: { offset, _ in offset < 0 },
      make: { closingSource(shape, events: $0, gap: 391...399) })
    let (source, sim) = (setUp.source, setUp.sim)
    let gap = HomeGap.rowID(lowerBound: 391)
    let index = try #require(source.index(of: setUp.tall))
    #expect(source.rowIDs[index - 1] == gap, "\(source.rowIDs[(index - 2)...].prefix(3).map(\.rawValue))")
    let height = try #require(Self.height(gap, in: sim))
    let offset = (height * shown * 3).rounded(.down) / 3
    Self.place(setUp, at: offset)
    return GapRowBetween(setUp: setUp, above: source.rowIDs[index - 2], gap: gap, offset: offset)
  }

  /// A list with a gap row right above the post being read, placed: the post above the gap row, and the post being
  /// read's offset.
  struct GapRowBetween {
    let setUp: ClosingSetUp
    let above: TimelineRowID
    let gap: TimelineRowID
    let offset: CGFloat
  }

  /// On a profile, with the post being read below a gap row and every post below it removed, the end row at its top
  /// would leave the gap row's sliver and itself on screen, and the post above ends above the ruler: it takes the
  /// ruler, and the gap row and the end row follow it. The `closingRowInBand` mutant keeps the end row at the removed
  /// post's top.
  @Test(arguments: [0.25, 0.5 - 1.0 / 216])
  func withAGapRowBetweenThePostAboveTakesTheRuler(shown: CGFloat) throws {
    for mutant in [nil, CollectionTimelineMutant.closingRowInBand] {
      let between = try gapRowBetweenSetUp(.profile, shown: shown, mutant: mutant)
      let (setUp, above, gap) = (between.setUp, between.above, between.gap)
      let (source, sim) = (setUp.source, setUp.sim)
      defer { sim.tearDown() }
      let closing = try #require(source.rowIDs.last)
      Self.deleteAndShow(setUp, alice: alice)
      #expect(source.rowIDs.suffix(3) == [above, gap, closing], "\(source.rowIDs.suffix(4).map(\.rawValue))")
      Self.expectPostAboveAtTheRuler(above, below: gap, in: sim, mutant: mutant)
    }
  }

  /// The same in a closed home window: the gap row then lies wholly below the window and leaves with the posts, so the
  /// gap row that closes the window takes the removed post's top, below the ruler, and the post above stands on it, on
  /// screen.
  @Test(arguments: [0.25, 0.5 - 1.0 / 216])
  func inAClosedWindowAGapRowAboveTheRemovedPostsLeavesWithThem(shown: CGFloat) throws {
    let between = try gapRowBetweenSetUp(.closedHome, shown: shown, mutant: nil)
    let (setUp, above, offset) = (between.setUp, between.above, between.offset)
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let closing = try #require(source.rowIDs.last)
    Self.deleteAndShow(setUp, alice: alice)
    #expect(source.index(of: between.gap) == nil, "the gap row stayed")
    #expect(source.rowIDs.suffix(2) == [above, closing], "\(source.rowIDs.suffix(3).map(\.rawValue))")
    #expect(sim.anchorRemovals == 1, "the anchored row was not removed")
    #expect(abs((sim.offset(of: closing) ?? .nan) - offset) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.visibleRows().contains { $0.rowID == above }, "the post above is off screen: \(sim.state())")
    sim.idle(3)
    Self.expectKept(.init(id: closing, offset: offset), in: sim, mutant: nil)
  }

  /// A home window over `events` that is not closed: it ends with its oldest post. `gap`: a gap the sync reports.
  func openSource(
    _ events: [Event], gap: ClosedRange<Int64>? = nil, mutant: HomeTimelineMutant? = nil
  ) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    if let gap { source.showGaps([gap]) }
    source.start(events, cut: false)
    source.tick(now: 1)
    return source
  }
}
