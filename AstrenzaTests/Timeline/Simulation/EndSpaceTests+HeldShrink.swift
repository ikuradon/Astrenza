import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A relaunch restores a picture post whose picture then learns it is wide, before the first touch (decision 0002,
/// "Reading position and unread badge"). With no post below it, it would end above the ruler: it takes the ruler in that
/// update, and the list holds, reports and saves it there. With an older post on screen below it, the list keeps holding
/// it where it was restored, above the ruler; a save then stores it at the ruler, where a relaunch would put it, also
/// while the older post's deletion waits under R11, and the list keeps holding it until the deletion shows. The
/// `heldOffScreen` mutant saves the restored offset, where none of the post shows.
extension EndSpaceTests {
  /// An older text post tall enough to show below the shrunk picture.
  static let olderText = String(repeating: "word ", count: 100)

  /// A position saved on a post, with the posts a relaunch shows.
  struct SavedList {
    let saved: HomeSavedPosition
    let events: [Event]

    var row: TimelineRowID { HomeTimelineSource.rowID(saved.post) }
  }

  /// The picture post saved where it took the place of the removed tall post (`shrinkingSurvivorSetUp`), before its
  /// picture learned its size, with the posts left after the removal.
  func survivorSavedBeforeItShrinks() throws -> SavedList {
    let list = try shrinkingSurvivorSetUp(mutant: nil)
    let (source, sim, survivor) = (list.setUp.source, list.setUp.sim, list.survivor)
    defer { sim.tearDown() }
    sim.step(userAction: true) { source.showWaitingChanges() }
    sim.idle(2)
    #expect(source.rowIDs.last == survivor, "\(sim.state())")
    #expect(sim.visibleRows().map(\.rowID) == [survivor], "\(sim.state())")
    let saved = try #require(source.savedPosition)
    #expect(saved.post == source.post(survivor)?.id, "saved \(saved)")
    #expect(abs(saved.offset - Double(list.offset)) <= Double(ContainerSimulation.geometryNoise), "saved \(saved)")
    let removed = Set(list.setUp.removed.map(\.id))
    return SavedList(saved: saved, events: list.setUp.events.filter { !removed.contains($0.id) })
  }

  /// The restored picture is the last post and shrinks before a touch, in both start-up orders: in the first frame of
  /// the shrink it is at the ruler and on screen, and the list holds and reports it there; a save before a touch stores
  /// it there.
  @Test func aRestoredPostThatShrinksBeforeATouchIsHeldAtTheRuler() throws {
    let list = try survivorSavedBeforeItShrinks()
    let (saved, events, survivor) = (list.saved, list.events, list.row)
    let size = try Self.size(3_000, 1_000)
    for listFirst in [false, true] {
      let (source, sim) = try relaunch(saved, events: events, listFirst: listFirst)
      defer { sim.tearDown() }
      sim.begin("restored", pinning: survivor)
      #expect(
        abs((sim.offset(of: survivor) ?? .nan) - CGFloat(saved.offset)) <= ContainerSimulation.geometryNoise,
        "\(sim.state())")
      sim.step { Self.learnSurvivorPicture(source, size) }
      let height = try #require(Self.height(survivor, in: sim))
      #expect(CGFloat(saved.offset) + height <= 0, "the shrink left the post on screen where it was: \(height)")
      #expect(sim.controller.restoredReference == .init(id: survivor, offset: 0), "the list holds another place")
      #expect(source.readingAnchor == TimelineAnchor(rowID: survivor, offset: 0), "the list reports another place")
      Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: false)
      #expect(sim.controller.restoredReference == .init(id: survivor, offset: 0), "the list holds another place")
      let again = source.savedPosition
      #expect(again?.post == saved.post && again?.offset == 0, "saved \(String(describing: again))")
    }
  }

  /// The restored picture shrinks above the ruler with an older post on screen below it, and that post's deletion waits
  /// on screen, in both start-up orders: the list holds the picture where it was restored, and a save stores it at the
  /// ruler. Shown, the deletion puts it there. The mutant saves the restored offset.
  @Test(arguments: [nil, HomeTimelineMutant.heldOffScreen])
  func aHeldPostThatShrankIsSavedAtTheRulerWhileTheDeletionBelowItWaits(homeMutant: HomeTimelineMutant?) throws {
    let list = try survivorSavedBeforeItShrinks()
    let (saved, events, survivor) = (list.saved, list.events, list.row)
    let size = try Self.size(3_000, 1_000)
    let older = Fix.event(alice, 100, content: Self.olderText)
    let olderRow = HomeTimelineSource.rowID(older.id)
    let restored = CollectionTimelineController.Reference(id: survivor, offset: CGFloat(saved.offset))
    for listFirst in [false, true] {
      let (source, sim) = try relaunch(saved, events: events + [older], listFirst: listFirst, homeMutant: homeMutant)
      defer { sim.tearDown() }
      sim.begin("restored", pinning: survivor)
      sim.step { Self.learnSurvivorPicture(source, size) }
      sim.step { source.receive([Fix.deletion(alice, 3_100, of: [older.id])]) }
      sim.idle(2)
      #expect(source.index(of: olderRow) != nil, "the deletion did not wait while on screen")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.visibleRows().map(\.rowID) == [olderRow], "\(sim.state())")
      #expect(sim.controller.restoredReference == restored, "the list holds another place")
      #expect(
        abs((sim.offset(of: survivor) ?? .nan) - restored.offset) <= ContainerSimulation.geometryNoise,
        "\(sim.state())")
      let position = try #require(source.savedPosition)
      #expect(position.post == saved.post)
      guard homeMutant == nil else {
        #expect(position.offset == saved.offset, "the mutant saved \(position.offset)")
        continue
      }
      #expect(position.offset == 0, "saved at \(position.offset), where the post shows none of itself")
      #expect(sim.controller.restoredReference == restored, "the save changed the place the list holds")
      sim.step(userAction: true) { source.showWaitingChanges() }
      #expect(source.index(of: olderRow) == nil, "\(sim.state())")
      Self.expectSurvivorAtTheRuler(survivor, in: sim, failing: false)
      #expect(source.savedPosition?.offset == 0)
    }
  }
}
