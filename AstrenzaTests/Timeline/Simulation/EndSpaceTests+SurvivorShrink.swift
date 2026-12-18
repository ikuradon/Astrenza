import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The survivor of a removal at the end of a list shrinks after the removed-anchor rule could place it (decision 0002,
/// "End of a list"): the post above the post being read is a single picture without `dim` that learns it is wide a tick
/// before the pill's tap that removes the post being read and the posts below it, in the tick of the tap, a tick after
/// it, or while a momentum holds it, released when the momentum ends. Wherever the shrink leaves every post ending above
/// the ruler, the survivor takes the ruler in the same update, the end space below it, and it shows in the first frame
/// of the change. The `endShowsNoPost` mutant keeps it at the removed post's top, above a screen of end space.
extension EndSpaceTests {
  static let survivorPicture = "https://media.example.com/survivor.jpg"

  /// When the survivor's picture learns its size, relative to the tap that removes the posts.
  enum ShrinkTiming: String, CaseIterable, Sendable {
    /// A tick before: the removal decides with the shrunk height (the control).
    case tickBefore
    /// In the tick of the tap: one tick removes the posts and measures the survivor.
    case sameTick
    /// The tick after: a height change alone.
    case tickAfter
  }

  /// A list ready for the removal: the survivor's row and the tall post's offset from the ruler.
  struct ShrinkingSurvivor {
    let setUp: ClosingSetUp
    let survivor: TimelineRowID
    let offset: CGFloat
  }

  /// An open home window: thirty posts, Bob's single picture without `dim`, the tall post read at the end with its top as
  /// far above the ruler as R6 still reads it (more than half of it on screen) and the end allows, and the short posts
  /// below it. The tall post and the posts below it are deleted and wait on screen.
  func shrinkingSurvivorSetUp(mutant: CollectionTimelineMutant?) throws -> ShrinkingSurvivor {
    let picture = Fix.event(bob, 400, content: Self.survivorPicture)
    let survivor = HomeTimelineSource.rowID(picture.id)
    var offset: CGFloat = 0
    let setUp = try endSetUp(
      postsAbove: true, lastAbove: picture, mutant: mutant, fits: { anchor, _ in anchor < -100 },
      placed: { setUp in
        let sim = setUp.sim
        guard let tall = Self.height(setUp.tall, in: sim), let anchor = sim.controller.currentReference() else {
          return false
        }
        let scale = sim.window.screen.scale
        // As deep as R6 still reads the tall post, or the list's end where that is higher, leaving room for the
        // survivor's shrink of about 170 pt to take it off screen.
        offset = max(((-tall / 2 + 2) * scale).rounded(.up) / scale, anchor.offset)
        guard offset < -200 else { return false }
        Self.place(setUp, at: offset)
        return true
      }, make: { openSource($0) })
    let (source, sim) = (setUp.source, setUp.sim)
    let height = try #require(Self.height(survivor, in: sim))
    #expect(offset + height > 1, "the picture post would not show at the tall post's top: \(sim.state())")
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: setUp.removed.map(\.id))]) }
    sim.idle(2)
    #expect(source.index(of: setUp.tall) != nil, "the deletion did not wait while on screen")
    return ShrinkingSurvivor(setUp: setUp, survivor: survivor, offset: offset)
  }

  /// The survivor's picture learns that it is `size`.
  static func learnSurvivorPicture(_ source: HomeTimelineSource, _ size: PictureSize) {
    source.receive(resolved: [.pictureSize(Self.survivorPicture, size), .image(Self.survivorPicture, .media)])
  }

  /// In the first frame of the change: the survivor at the ruler and on screen, no violation; then kept, with end space
  /// below it. With the mutant (not in the control): no post on screen and the anchor check fails.
  static func expectSurvivorAtTheRuler(
    _ survivor: TimelineRowID, in sim: ContainerSimulation, failing: Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let posts = sim.visibleRows().filter { sim.source.row($0.rowID)?.content.isPost == true }
    guard !failing else {
      #expect(posts.isEmpty, "the mutant left a post on screen: \(sim.state())", sourceLocation: sourceLocation)
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved || $0.kind == .anchorLost },
        "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
      return
    }
    #expect(posts.map(\.rowID) == [survivor], "\(sim.state())", sourceLocation: sourceLocation)
    #expect(
      abs((sim.offset(of: survivor) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())",
      sourceLocation: sourceLocation)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
    sim.idle(3)
    expectKept(.init(id: survivor, offset: 0), in: sim, mutant: nil, sourceLocation: sourceLocation)
  }

  /// The shrink a tick before the tap (the control: the removed-anchor rule sees the shrunk height, with or without the
  /// mutant), in the tick of the tap, and a tick after it.
  @Test(arguments: ShrinkTiming.allCases, [nil, CollectionTimelineMutant.endShowsNoPost])
  func aSurvivorThatShrinksAtTheEndTakesTheRuler(timing: ShrinkTiming, mutant: CollectionTimelineMutant?) throws {
    let list = try shrinkingSurvivorSetUp(mutant: mutant)
    let (source, sim, survivor) = (list.setUp.source, list.setUp.sim, list.survivor)
    defer { sim.tearDown() }
    let before = try #require(Self.height(survivor, in: sim))
    let size = try Self.size(3_000, 1_000)
    switch timing {
    case .tickBefore:
      sim.step { Self.learnSurvivorPicture(source, size) }
      sim.step(userAction: true) { source.showWaitingChanges() }
    case .sameTick:
      sim.step(userAction: true) {
        source.showWaitingChanges()
        Self.learnSurvivorPicture(source, size)
      }
    case .tickAfter:
      sim.step(userAction: true) { source.showWaitingChanges() }
      #expect(sim.visibleRows().contains { $0.rowID == survivor }, "off screen before it shrinks: \(sim.state())")
      #expect(Self.height(survivor, in: sim) == before, "the picture shrank before the tick after the tap")
      sim.step { Self.learnSurvivorPicture(source, size) }
    }
    #expect(source.index(of: list.setUp.tall) == nil && source.rowIDs.last == survivor, "\(sim.state())")
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    let after = try #require(Self.height(survivor, in: sim))
    #expect(list.offset + after <= 0, "the shrink left the survivor on screen at the removed post's top: \(after)")
    Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: mutant != nil && timing != .tickBefore)
  }

  /// The survivor took the removed post's top and shows; its shrink waits while the list coasts and applies when the
  /// momentum ends, in the batch that releases it.
  @Test(arguments: [nil, CollectionTimelineMutant.endShowsNoPost])
  func aSurvivorShrinkHeldByAMomentumTakesTheRulerWhenItEnds(mutant: CollectionTimelineMutant?) throws {
    let list = try shrinkingSurvivorSetUp(mutant: mutant)
    let (source, sim, survivor) = (list.setUp.source, list.setUp.sim, list.survivor)
    defer { sim.tearDown() }
    let before = try #require(Self.height(survivor, in: sim))
    let size = try Self.size(3_000, 1_000)
    sim.step(userAction: true) { source.showWaitingChanges() }
    sim.idle(3)
    #expect(source.rowIDs.last == survivor, "\(sim.state())")
    #expect(
      abs((sim.offset(of: survivor) ?? .nan) - list.offset) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.visibleRows().contains { $0.rowID == survivor }, "\(sim.state())")
    sim.begin("coast at the end", moving: true)
    sim.momentum.isDecelerating = true
    sim.idle(2)
    sim.step { Self.learnSurvivorPicture(source, size) }
    sim.idle(3)
    #expect(Self.height(survivor, in: sim) == before, "the shrink applied during the momentum")
    sim.momentum.isDecelerating = false
    sim.step()
    let after = try #require(Self.height(survivor, in: sim))
    #expect(after < before - 100, "the held shrink did not apply")
    #expect(list.offset + after <= 0, "the shrink left the survivor on screen at the removed post's top: \(after)")
    Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: mutant != nil)
  }
}
