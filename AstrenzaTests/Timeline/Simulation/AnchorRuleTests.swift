import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// Anchor rule R6 (decision 0002) in the real container: the row containing the ruler is the anchor while more
/// than half of it is visible (of its own height or of the visible area's), else the next row. Run in the
/// frame-stepped simulation (seed 1, resolves off, so only the scripted growth resizes a row); the simulation
/// picks its anchor with the same picker as the container's reference.
@MainActor
@Suite(.serialized)
struct AnchorRuleTests {
  static let tall = TimelineRowID("e00112")
  static let top = TimelineRowID("e00100")

  /// A tall post (grown by 1600 pt) fills the screen with a 1 pt sliver of the next row visible below it: the
  /// tall post is the anchor and the reading position. Its own growth keeps it within 1 pt; the next row moves
  /// down by the growth (expected: it is below the post being read).
  @Test func tallPostWithASliverOfTheNextRowKeepsItsPlaceWhenItGrows() {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    sim.store.enqueue(.growth(Self.tall, points: 1_600))
    sim.idle(2)
    Self.place(sim, Self.tall, offset: 0)
    let height = Self.height(Self.tall, in: sim)
    let offset = sim.viewport.height - height - 1
    Self.place(sim, Self.tall, offset: offset)
    let next = sim.store.rows[(sim.store.index(of: Self.tall) ?? 0) + 1].id
    let sliver = sim.visibleRows().first { $0.rowID == next }
    #expect(sliver.map { abs(Double(sim.viewport.maxY) - $0.minY - 1) < 1e-6 } == true, "\(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == Self.tall, "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == Self.tall, "\(sim.state())")
    #expect(sim.store.readingAnchor?.rowID == Self.tall, "the reading position is not the tall post")
    let nextTop = Self.offset(next, in: sim)
    sim.begin("growth of the anchored tall post", moving: false)
    sim.store.enqueue(.growth(Self.tall, points: 100))
    sim.idle(10)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs(Self.offset(Self.tall, in: sim) - offset) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(abs(Self.offset(next, in: sim) - nextTop - 100) < 1e-6, "the next row did not move down by the growth")
  }

  /// The top row scrolled almost past (2 pt of it below the ruler): the next row is the anchor. Growth of the
  /// top row does not move the next row; the top row's top moves up by the growth.
  @Test func topRowScrolledAlmostPastDoesNotMoveTheNextRowWhenItGrows() {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    Self.place(sim, Self.top, offset: 0)
    let height = Self.height(Self.top, in: sim)
    Self.place(sim, Self.top, offset: 2 - height)
    let next = sim.store.rows[(sim.store.index(of: Self.top) ?? 0) + 1].id
    #expect(sim.topAnchor()?.frame.rowID == next, "\(sim.state())")
    #expect(sim.controller.currentReference()?.id == next, "\(sim.state())")
    #expect(abs(Self.offset(next, in: sim) - 2) < 1e-6, "\(sim.state())")
    sim.begin("growth of a top row with a sliver visible", moving: false)
    sim.store.enqueue(.growth(Self.top, points: 100))
    sim.idle(10)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs(Self.offset(next, in: sim) - 2) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(abs(Self.offset(Self.top, in: sim) - (2 - height - 100)) < 1e-6, "\(sim.state())")
  }

  /// No later row visible: the list scrolled past its end, with the last row's top 70% of its height above the
  /// ruler (less than half of it, and less than half of the visible area, shown) and nothing below it. The last
  /// row stays the anchor and the container's reference (R6 fallback, not the half-viewport criterion).
  ///
  /// Its growth leaves the container nothing to compensate (no row above the reference changes), but a list at
  /// rest cannot stay past its end: when the content size changes, the scroll view itself returns the offset to
  /// its maximum. In the app the list is past its end only under a finger or while it bounces back, and growth
  /// is held during the bounce (decision 0002 "Hold"). So the growth step checks the end position the scroll
  /// view returns to, not the 1 pt anchor bound (which `tallPost…` and `topRow…` check for the other R6 cases).
  @Test func lastRowLessThanHalfVisibleIsTheReferencePastTheEnd() throws {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let last = try #require(sim.store.rows.last?.id)
    Self.place(sim, last, offset: 0)
    let height = Self.height(last, in: sim)
    let scale = sim.window.screen.scale
    let target = -((0.7 * height) * scale).rounded() / scale
    sim.beginSetup("scroll past the end")
    sim.step(scroll: Self.offset(last, in: sim) - target)
    sim.idle(10)
    #expect(abs(Self.offset(last, in: sim) - target) < 1e-6, "\(sim.state())")
    let shown = height + target
    #expect(shown > 0 && shown < height / 2 && shown < sim.viewport.height / 2, "\(sim.state())")
    #expect(sim.visibleRows().map(\.rowID) == [last], "a row other than the last is visible: \(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == last, "\(sim.state())")
    let reference = sim.controller.currentReference()
    #expect(reference?.id == last && abs((reference?.offset ?? .nan) - target) < 1e-6, "\(sim.state())")
    sim.store.enqueue(.growth(last, points: 100))
    sim.idle(10)
    let collectionView = sim.collectionView
    let end =
      collectionView.contentSize.height + collectionView.adjustedContentInset.bottom
      - collectionView.bounds.height
    #expect(abs(Self.height(last, in: sim) - height - 100) < 1e-6, "the last row did not grow")
    #expect(abs(collectionView.contentOffset.y - end) < 1e-6, "the list did not return to its end: \(sim.state())")
  }

  /// Places `id` at `offset` from the ruler through the restore path and lets the list settle, then scrolls one
  /// device pixel down and back as a user would have scrolled there: that ends the restored reference
  /// (`RestoreReferenceTests`), so rule R6 alone picks the reference these cases check.
  private static func place(_ sim: ContainerSimulation, _ id: TimelineRowID, offset: CGFloat) {
    sim.store.requestRestore(TimelineAnchor(rowID: id, offset: offset))
    sim.controller.applyPendingRestore()
    sim.idle(10)
    let pixel = 1 / sim.window.screen.scale
    sim.step(scroll: pixel)
    sim.step(scroll: -pixel)
    sim.idle(2)
    #expect(sim.controller.restoredReference == nil, "the restored reference did not end: \(sim.state())")
  }

  private static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return 0 }
    return sim.controller.layout.heights[index]
  }

  /// The row's laid-out top minus the ruler (also for rows off screen).
  private static func offset(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return .nan }
    return sim.controller.layout.top(of: index) - sim.controller.rulerY
  }
}
