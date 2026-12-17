import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The end space at a momentum's end, and a removal whose survivor above would end above the ruler (decision 0002, "End
/// of a list", "Removed anchor").
extension EndSpaceTests {
  static let tallPicture = "https://media.example.com/tall.jpg"
  /// Twelve lines of text and a picture box: a post several times as tall as a one-line post.
  static let tallText = String(repeating: "word ", count: 150) + tallPicture

  /// After a shrink at the end, the reader flings back up: no frame of the coast changes UIKit's content size (the
  /// momentum hold keeps layout changes out of a deceleration); the end space goes in the frame the momentum ends, or a
  /// touch begins, and nothing moves. The `endSpaceTrimWhileDecelerating` mutant trims in every frame of the coast.
  @Test(arguments: [nil, CollectionTimelineMutant.endSpaceTrimWhileDecelerating], [false, true])
  func aCoastBackUpKeepsTheEndSpaceUntilTheMomentumEnds(
    mutant: CollectionTimelineMutant?, endsWithATouch: Bool
  ) throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    let controller = sim.controller
    #expect(controller.layout.endSpace > 100, "\(sim.state())")
    let height = controller.layout.contentHeight
    #expect(sim.collectionView.contentSize.height == height)
    sim.begin("coast back up", moving: true)
    sim.momentum.isDecelerating = true
    var changes = 0
    for _ in 0..<40 {
      sim.step(scroll: -8)
      if controller.layout.contentHeight != height || sim.collectionView.contentSize.height != height { changes += 1 }
    }
    guard mutant == nil else {
      #expect(changes > 0, "the mutant changed no content size during the coast")
      return
    }
    #expect(changes == 0, "\(changes) frames of the coast changed the content size")
    #expect(controller.layout.endSpace > 0, "the end space went during the coast: \(sim.state())")
    let anchor = try #require(controller.currentReference())
    sim.begin(endsWithATouch ? "a touch" : "the momentum ends", moving: false)
    sim.momentum.isTracking = endsWithATouch
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(controller.layout.endSpace == 0, "the end space stayed after the coast: \(sim.state())")
    #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight)
    #expect(abs((sim.offset(of: anchor.id) ?? .nan) - anchor.offset) <= ContainerSimulation.geometryNoise)
    sim.momentum.isTracking = false
    sim.idle(3)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The list ends with a tall post being read, its top above the ruler by more than the height of the post above it,
  /// and the posts below it; they are all deleted, shown by the pill's tap. With no post below, the post above takes
  /// the removed post's place, but it would end above the ruler there: its top goes to the ruler instead, in the same
  /// update, and the end space fills the screen below it. The `survivorAboveScreen` mutant leaves it above the ruler.
  @Test(arguments: [nil, CollectionTimelineMutant.survivorAboveScreen])
  func removingATallPostBeingReadAtTheEndKeepsThePostAboveOnScreen(mutant: CollectionTimelineMutant?) throws {
    let above = Fix.event(bob, 400)
    let tall = Fix.event(alice, 390, content: Self.tallText)
    let aboveRow = HomeTimelineSource.rowID(above.id)
    let tallRow = HomeTimelineSource.rowID(tall.id)
    // As many posts below the tall one as put its top far enough above the ruler at the end of the list.
    var found: (sim: ContainerSimulation, removed: [Event])?
    var source = HomeTimelineSource(authors: [alice, bob])
    for count in 1...12 {
      let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
      source = start(last: [above, tall] + below)
      let sim = ContainerSimulation(home: source, mutant: mutant)
      Self.toEnd(sim)
      if let anchor = sim.controller.currentReference(), anchor.id == tallRow,
        let height = Self.height(aboveRow, in: sim), anchor.offset + height < -8
      {
        found = (sim, [tall] + below)
        break
      }
      sim.tearDown()
    }
    let (sim, removed) = try #require(found, "no list ends with the tall post read far enough above the ruler")
    defer { sim.tearDown() }
    let aboveHeight = try #require(Self.height(aboveRow, in: sim))
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: removed.map(\.id))]) }
    sim.idle(2)
    #expect(source.index(of: tallRow) != nil, "the deletion did not wait while on screen")
    sim.step(userAction: true) { source.showWaitingChanges() }
    #expect(source.rowIDs.last == aboveRow, "\(sim.state())")
    #expect(sim.anchorRemovals == 1, "the simulation did not see the anchored row removed")
    let offset = try #require(sim.offset(of: aboveRow))
    guard mutant == nil else {
      #expect(offset + aboveHeight <= 0, "the mutant left the post above on screen at \(offset)")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved || $0.kind == .anchorLost },
        "\(sim.violations.map(\.description))")
      return
    }
    #expect(abs(offset) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.visibleRows().contains { $0.rowID == aboveRow }, "\(sim.state())")
    sim.idle(3)
    Self.expectKept(.init(id: aboveRow, offset: 0), in: sim, mutant: nil)
  }
}
