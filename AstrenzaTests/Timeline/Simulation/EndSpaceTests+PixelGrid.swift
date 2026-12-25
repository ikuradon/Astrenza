import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A placement is judged where UIKit shows it (decision 0002, "End of a list"): UIKit holds the content offset on the
/// device's pixel grid, and the ruler is the bars' inset below it, which need not be on that grid. A post kept less than
/// half a pixel below the ruler's end shows under one inset and lands at the ruler's end under another: after a change
/// of the bars' inset and at a relaunch, it takes the ruler in the same update, a save stores it there, and one whole
/// pixel stays exact. The `endCheckUnaligned`, `showsUnaligned` and `placementUnaligned` mutants judge the requested
/// offset.
extension EndSpaceTests {
  /// The survivor of a removal kept `overlap` below the ruler's end under a bars' inset of a quarter point.
  struct SubPixelSurvivor {
    let setUp: ClosingSetUp
    let survivor: TimelineRowID
    /// The position saved there, before any touch.
    let saved: HomeSavedPosition
  }

  /// A twelfth of a point: a quarter of a pixel at three pixels per point, on screen where the ruler is a quarter point
  /// off the grid and rounded away where it is on it.
  static let subPixel: CGFloat = 1.0 / 12

  /// An open home window with a short post above the tall post, which is read one pixel inside that post's height above
  /// the ruler at the end. The tall post and every post below it are deleted and wait on screen. The list's view moves a
  /// quarter point down (the bars' inset is a quarter point), the reader scrolls the tall post to a twelfth of a point
  /// inside that post's height above the ruler, and the deletion is shown: the post above takes the tall post's top and
  /// shows a twelfth of a point of itself, exactly, and that is saved.
  func subPixelSurvivorSetUp(mutant: CollectionTimelineMutant?) throws -> SubPixelSurvivor {
    var survivor: TimelineRowID?
    let setUp = try endSetUp(
      postsAbove: true, mutant: mutant, fits: { anchor, _ in anchor < 0 },
      placed: { setUp in
        guard let index = setUp.source.index(of: setUp.tall), index > 0 else { return false }
        let above = setUp.source.rowIDs[index - 1]
        guard let height = Self.height(above, in: setUp.sim) else { return false }
        survivor = above
        guard Self.canPlace(setUp, at: -(height - 1.0 / 3)) else { return false }
        Self.place(setUp, at: -(height - 1.0 / 3))
        return true
      }, make: { openSource($0) })
    let (source, sim) = (setUp.source, setUp.sim)
    let row = try #require(survivor)
    let height = try #require(Self.height(row, in: sim))
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: setUp.removed.map(\.id))]) }
    sim.idle(2)
    #expect(source.index(of: setUp.tall) != nil, "the deletion did not wait while on screen")
    sim.beginSetup("bars a quarter point lower")
    sim.step(before: { Self.moveView(of: sim, down: 0.25) })
    let tall = try #require(sim.offset(of: setUp.tall))
    sim.step(scroll: tall + height - Self.subPixel)
    sim.idle(2)
    #expect(sim.controller.barInsets.top == 0.25, "the bars' inset is \(sim.controller.barInsets.top)")
    #expect(sim.controller.currentReference()?.id == setUp.tall, "the tall post is not read: \(sim.state())")
    let offset = try #require(sim.offset(of: setUp.tall))
    #expect(abs(offset + height - Self.subPixel) < 1e-9, "the tall post is at \(offset): \(sim.state())")
    sim.begin("deletion shown", moving: false)
    sim.step(userAction: true) { source.showWaitingChanges() }
    sim.idle(3)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(source.index(of: setUp.tall) == nil && source.rowIDs.last == row, "\(sim.state())")
    #expect(sim.visibleRows().map(\.rowID) == [row], "\(sim.state())")
    let kept = try #require(sim.offset(of: row))
    #expect(abs(kept + height - Self.subPixel) < 1e-9, "the post above is at \(kept): \(sim.state())")
    let saved = try #require(source.savedPosition)
    #expect(saved.post == source.post(row)?.id && abs(saved.offset - Double(offset)) < 1e-9, "saved \(saved)")
    return SubPixelSurvivor(setUp: setUp, survivor: row, saved: saved)
  }

  /// The list's view `points` lower in its window and that much shorter at its top, as a bar a fraction of a point
  /// taller puts it.
  static func moveView(of sim: ContainerSimulation, down points: CGFloat) {
    var frame = sim.window.bounds
    frame.origin.y += points
    frame.size.height -= points
    sim.controller.view.frame = frame
  }

  /// The view goes back to the window's bounds: the inset is zero, and the post kept a twelfth of a point on screen
  /// would land at the ruler's end. It takes the ruler in that layout pass, before the frame shows, and a save before a
  /// touch stores it there. The `endCheckUnaligned` mutant leaves it at the ruler's end with no post on screen; the
  /// `showsUnaligned` mutant saves the offset reported before the inset changed, where none of the post shows.
  @Test(arguments: [nil, CollectionTimelineMutant.endCheckUnaligned, .showsUnaligned])
  func aPostLessThanAPixelOnScreenTakesTheRulerWhenTheBarsChange(mutant: CollectionTimelineMutant?) throws {
    let list = try subPixelSurvivorSetUp(mutant: mutant)
    let (source, sim, survivor) = (list.setUp.source, list.setUp.sim, list.survivor)
    defer { sim.tearDown() }
    sim.begin("bars back", moving: false)
    sim.step(before: { sim.controller.view.frame = sim.window.bounds })
    #expect(sim.controller.barInsets.top == 0, "the bars' inset is \(sim.controller.barInsets.top)")
    guard mutant != .endCheckUnaligned else {
      Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: true)
      return
    }
    Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: false)
    // The list reports a correction with its next batch or scroll: the save itself judges the reported offset here.
    #expect(
      source.readingAnchor?.offset == CGFloat(list.saved.offset),
      "the list reported \(String(describing: source.readingAnchor))")
    let saved = try #require(source.savedPosition)
    #expect(saved.post == list.saved.post)
    if mutant == .showsUnaligned {
      #expect(saved.offset == list.saved.offset, "the mutant saved \(saved.offset)")
    } else {
      #expect(saved.offset == 0, "saved at \(saved.offset), where the post shows none of itself")
    }
  }

  /// The position saved under the quarter-point inset, restored under none, in both start-up orders: with no post below
  /// it, where no post would show, and with older posts below it, where they would and the saved post would not. It is
  /// at the ruler, on screen, held and reported there before the first frame, and saved there again before a touch.
  /// The `showsUnaligned` mutant restores it where none of it shows when older posts show; with none, the check that a
  /// post shows puts it at the ruler all the same. The `placementUnaligned` mutant misses either way.
  @Test(arguments: [false, true], [nil, CollectionTimelineMutant.showsUnaligned, .placementUnaligned])
  func aPositionSavedLessThanAPixelOnScreenIsRestoredAtTheRuler(
    olderPosts: Bool, mutant: CollectionTimelineMutant?
  ) throws {
    let list = try subPixelSurvivorSetUp(mutant: nil)
    list.setUp.sim.tearDown()
    let removed = Set(list.setUp.removed.map(\.id))
    let older = olderPosts ? (0..<3).map { Fix.event(alice, 100 - 10 * Int64($0)) } : []
    let failing = mutant == .placementUnaligned || (mutant == .showsUnaligned && olderPosts)
    for listFirst in [false, true] {
      let relaunched = try relaunch(
        list.saved, events: list.setUp.events.filter { !removed.contains($0.id) } + older, listFirst: listFirst,
        mutant: mutant)
      defer { relaunched.sim.tearDown() }
      #expect(relaunched.sim.controller.barInsets.top == 0)
      Self.expectRestoredAtTheRuler(list.survivor, source: relaunched.source, sim: relaunched.sim, failing: failing)
      if olderPosts, !failing {
        let shown = relaunched.sim.visibleRows().map(\.rowID)
        #expect(shown.contains(HomeTimelineSource.rowID(older[0].id)), "\(relaunched.sim.state())")
      }
    }
  }

  /// How far a saved position's post would reach below the ruler at its saved offset.
  enum SavedOverlap: String, CaseIterable, Sendable {
    /// It ends at the ruler.
    case zero
    /// A quarter of a pixel.
    case twelfthOfAPoint
    case tenthOfAPoint
    /// One whole pixel: it shows, exactly where it was saved.
    case onePixel

    var points: CGFloat {
      switch self {
      case .zero: 0
      case .twelfthOfAPoint: 1.0 / 12
      case .tenthOfAPoint: 0.1
      case .onePixel: 1.0 / 3
      }
    }
  }

  /// A relaunch restores the last post of an open home window saved with its bottom `overlap` below the ruler, in both
  /// start-up orders. Less than half a pixel lands at the ruler's end on the grid: the post takes the ruler before the
  /// first frame. One whole pixel lands exactly where it was saved. The `placementUnaligned` mutant restores a sub-pixel
  /// overlap where no post shows.
  @Test(arguments: SavedOverlap.allCases, [nil, CollectionTimelineMutant.placementUnaligned])
  func aPositionSavedAtThePixelBoundaryShowsItsPost(
    overlap: SavedOverlap, mutant: CollectionTimelineMutant?
  ) throws {
    let last = Fix.event(alice, 400)
    let events = middle + [last]
    let row = HomeTimelineSource.rowID(last.id)
    let height: CGFloat
    do {
      let sim = ContainerSimulation(home: openSource(events))
      defer { sim.tearDown() }
      Self.toEnd(sim)
      height = try #require(Self.height(row, in: sim))
    }
    let saved = HomeSavedPosition(post: last.id, offset: Double(overlap.points - height))
    let subPixel = overlap == .twelfthOfAPoint || overlap == .tenthOfAPoint
    for listFirst in [false, true] {
      let relaunched = try relaunch(saved, events: events, listFirst: listFirst, mutant: mutant)
      defer { relaunched.sim.tearDown() }
      if overlap == .onePixel {
        Self.expectRestoredExactly(row, at: CGFloat(saved.offset), source: relaunched.source, sim: relaunched.sim)
      } else {
        Self.expectRestoredAtTheRuler(
          row, source: relaunched.source, sim: relaunched.sim, failing: subPixel && mutant != nil)
      }
    }
  }

  /// Before the first frame and after it: the restored post exactly at `offset`, on screen, held and reported there, and
  /// saved there again before a touch.
  static func expectRestoredExactly(
    _ row: TimelineRowID, at offset: CGFloat, source: HomeTimelineSource, sim: ContainerSimulation,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    sim.begin("restored", pinning: row)
    for frame in 0..<2 {
      if frame > 0 { sim.idle(3) }
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
      #expect(
        abs((sim.offset(of: row) ?? .nan) - offset) <= ContainerSimulation.geometryNoise, "\(sim.state())",
        sourceLocation: sourceLocation)
      #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())", sourceLocation: sourceLocation)
    }
    #expect(sim.controller.restoredReference == .init(id: row, offset: offset), sourceLocation: sourceLocation)
    #expect(source.readingAnchor == TimelineAnchor(rowID: row, offset: offset), sourceLocation: sourceLocation)
    let again = source.savedPosition
    #expect(
      again.map { HomeTimelineSource.rowID($0.post) } == row && again?.offset == Double(offset),
      "saved again before a touch: \(String(describing: again))", sourceLocation: sourceLocation)
  }
}
