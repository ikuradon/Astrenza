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

  /// Places `id` at `offset` from the ruler through the restore path and lets the list settle.
  private static func place(_ sim: ContainerSimulation, _ id: TimelineRowID, offset: CGFloat) {
    sim.store.requestRestore(TimelineAnchor(rowID: id, offset: offset))
    sim.controller.applyPendingRestore()
    sim.idle(10)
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
