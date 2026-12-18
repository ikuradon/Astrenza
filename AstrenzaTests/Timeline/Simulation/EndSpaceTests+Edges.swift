import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The end space at a momentum, a pull past the end, a removal whose survivor above would end above the ruler, and a
/// restore into content shorter than when its position was saved (decision 0002, "End of a list", "Removed anchor").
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
    let space = controller.layout.endSpace
    #expect(space > 100 && space < 300, "the coast does not cover the end space: \(sim.state())")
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
    var tried: [String] = []
    var source = HomeTimelineSource(authors: [alice, bob])
    for count in 1...12 {
      let below = (0..<count).map { Fix.event(alice, 380 - 10 * Int64($0)) }
      source = start(last: [above, tall] + below)
      let sim = ContainerSimulation(home: source, mutant: mutant)
      Self.toEnd(sim)
      let anchor = sim.controller.currentReference()
      let height = Self.height(aboveRow, in: sim) ?? .nan
      tried.append("\(count) below: tall at \(sim.offset(of: tallRow) ?? .nan), anchor at \(anchor?.offset ?? .nan)")
      if let anchor, anchor.id == tallRow, anchor.offset + height < -8 {
        found = (sim, [tall] + below)
        break
      }
      sim.tearDown()
    }
    let (sim, removed) = try #require(found, "no list puts the tall post far enough above the ruler: \(tried)")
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

  /// A reading position saved while end space kept it (the post being read and the posts below it deleted at the end),
  /// restored at a relaunch whose list has no rows below it: the restore gets the end space it needs and lands exactly,
  /// and a later height change (a picture above learning its size) does not let UIKit clamp it.
  @Test func aPositionSavedOverEndSpaceIsRestoredExactlyAtARelaunch() throws {
    let top = Fix.event(bob, 3_050, content: Self.picture)
    let last = (0..<4).map { Fix.event(alice, 500 - 10 * Int64($0)) }
    let source = start(first: [top], last: last)
    let saved: HomeSavedPosition
    let deleted: [EventID]
    do {
      let sim = ContainerSimulation(home: source)
      defer { sim.tearDown() }
      Self.toEnd(sim)
      let anchor = try #require(sim.controller.currentReference())
      let index = try #require(source.index(of: anchor.id))
      #expect(index > 0 && index < source.rowIDs.count - 1, "\(sim.state())")
      deleted = source.rowIDs[index...].compactMap { source.post($0)?.id }
      sim.begin("deleted at the end", moving: false)
      sim.step { source.receive([Fix.deletion(alice, 3_100, of: deleted)]) }
      sim.idle(2)
      sim.step(userAction: true) { source.showWaitingChanges() }
      sim.idle(3)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.controller.layout.endSpace > 0, "no end space kept the position: \(sim.state())")
      saved = try #require(source.savedPosition)
    }
    let remaining = ([top] + middle + last).filter { event in !deleted.contains(event.id) }
    let post = try #require(remaining.first { $0.id == saved.post })
    let relaunched = HomeTimelineSource(authors: [alice, bob])
    relaunched.start(remaining, cut: false)
    relaunched.restore(HomeRestore(saved: saved, order: HomeOrder(createdAt: post.createdAt, id: post.id)))
    let sim = ContainerSimulation(home: relaunched, listFirst: true)
    defer { sim.tearDown() }
    let row = HomeTimelineSource.rowID(saved.post)
    sim.begin("restored", pinning: row)
    let restored = try #require(sim.offset(of: row))
    #expect(abs(Double(restored) - saved.offset) <= Double(ContainerSimulation.geometryNoise), "\(sim.state())")
    #expect(sim.controller.layout.endSpace > 0, "the restore needed no end space: \(sim.state())")
    sim.idle(3)
    let topRow = HomeTimelineSource.rowID(top.id)
    let topBefore = try #require(Self.height(topRow, in: sim))
    let size = try Self.size(3_000, 1_000)
    sim.step { relaunched.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    #expect(try #require(Self.height(topRow, in: sim)) < topBefore - 100, "the picture above did not shrink")
    Self.expectKept(.init(id: row, offset: CGFloat(saved.offset)), in: sim, mutant: nil)
  }

  /// The reader pulls the list 40 pt past its end, and a picture below the post being read learns it is wide: the end
  /// space covers the offset that keeps the post being read without the pull, so the content ends where it ended: UIKit
  /// takes the pull back at the shrink's layout update when the content's size changes there at all (by a rounding error
  /// too), else the bounce does when the finger lifts. Either way the offset ends exactly at the content's end and the
  /// post lower by the pull. End space for the pull would hold the list past the end the content allows. Not judged by
  /// the anchor chain, which expects the pull to stay.
  @Test func aPullPastTheEndBeforeAShrinkGetsNoEndSpaceForThePull() throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let controller = sim.controller
    let row = HomeTimelineSource.rowID(last.id)
    let before = try #require(Self.height(row, in: sim))
    let pastEnd = {
      sim.collectionView.contentOffset.y - controller.maximumOffsetY(contentHeight: controller.layout.contentHeight)
    }
    sim.beginSetup("pulled past the end")
    sim.momentum.isTracking = true
    sim.step(scroll: 40)
    let pull = pastEnd()
    #expect(abs(pull - 40) <= 0.01, "\(sim.state())")
    let anchor = try #require(controller.currentReference())
    #expect(anchor.id != row, "the picture's post is the one being read: \(sim.state())")
    let size = try Self.size(3_000, 1_000)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    #expect(try #require(Self.height(row, in: sim)) < before - 100, "the box did not shrink")
    let space = controller.layout.endSpace
    #expect(space > 0, "\(sim.state())")
    #expect(abs(pastEnd() - pull) <= ContainerSimulation.geometryNoise || abs(pastEnd()) <= 1e-9, "\(sim.state())")
    sim.momentum.isTracking = false
    sim.step(scroll: -max(0, pastEnd()))
    #expect(abs(pastEnd()) <= ContainerSimulation.geometryNoise, "\(pastEnd()) pt past the end after the bounce")
    #expect(controller.layout.endSpace == space, "the bounce changed the end space: \(sim.state())")
    let moved = (sim.offset(of: anchor.id) ?? .nan) - anchor.offset
    #expect(abs(moved - pull) <= ContainerSimulation.geometryNoise, "the post moved \(moved) pt")
    Self.expectEndOnThePixelGrid(in: sim)
  }

  /// The post being read and the posts below it are deleted at the end, shown by the pill's tap: the batch removing
  /// them gets its end space inside its update, before UIKit reads the shorter content's size, so UIKit never moves the
  /// offset itself in that frame.
  @Test func aRemovalAtTheEndGetsItsEndSpaceBeforeUIKitReadsTheContentSize() throws {
    let source = start(last: (0..<4).map { Fix.event(alice, 500 - 10 * Int64($0)) })
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let anchor = try #require(sim.controller.currentReference())
    let index = try #require(source.index(of: anchor.id))
    let survivor = source.rowIDs[index - 1]
    let deleted = source.rowIDs[index...].compactMap { source.post($0)?.id }
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: deleted)]) }
    sim.idle(2)
    let scrolls = sim.scrollsNotByTheContainer
    let offset = sim.collectionView.contentOffset.y
    sim.step(userAction: true) { source.showWaitingChanges() }
    #expect(source.rowIDs.last == survivor, "\(sim.state())")
    #expect(
      sim.scrollsNotByTheContainer == scrolls,
      "UIKit moved the offset in the removal's frame: \(offset) -> \(sim.collectionView.contentOffset.y)")
    sim.idle(3)
    Self.expectKept(.init(id: survivor, offset: anchor.offset), in: sim, mutant: nil)
  }
}
