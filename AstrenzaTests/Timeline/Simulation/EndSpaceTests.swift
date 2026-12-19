import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The end of a list (decision 0002, "End of a list"): a change that keeps the post being read in place but leaves
/// less content below the screen's top than the screen shows gets that shortfall as end space below the last row, in
/// the same layout update, so UIKit does not clamp the offset and move the post down. The end space shrinks only to
/// what the offset still needs: as the user scrolls back up, or as an older page is appended. Home's list on real
/// data, scrolled to its end; the `endShrinkClamped` mutant adds no end space and must move the post being read.
@MainActor
@Suite(.serialized)
struct EndSpaceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  static let picture = "https://media.example.com/end.jpg"
  static let page = "https://example.com/end-page"
  static let pageImage = "https://example.com/og/end.png"

  /// Thirty text posts.
  var middle: [Event] { (0..<30).map { Fix.event(alice, 3_000 - 10 * Int64($0)) } }

  /// `first` (the newest posts), `middle`, then `last` (the oldest posts), all shown at once: no row closes the window.
  func start(first: [Event] = [], last: [Event]) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(first + middle + last, cut: false)
    source.tick(now: 1)
    return source
  }

  static func size(_ width: Int, _ height: Int) throws -> PictureSize {
    try #require(PictureSize(width: width, height: height))
  }

  /// Scrolls until the screen's bottom is the last row's bottom, at most 400 pt a frame, so the rows are measured before
  /// they come near, as a reader's scroll measures them: a jump over estimated rows can leave end space from their
  /// estimates.
  static func toEnd(_ sim: ContainerSimulation, sourceLocation: SourceLocation = #_sourceLocation) {
    sim.beginSetup("to the end")
    for _ in 0..<80 {
      let controller = sim.controller
      let end = controller.maximumOffsetY(contentHeight: controller.layout.contentHeight)
      let delta = end - sim.collectionView.contentOffset.y
      if abs(delta) < 1e-9 { break }
      sim.step(scroll: min(delta, 400))
    }
    sim.idle(3)
    #expect(sim.controller.layout.endSpace == 0, "end space on the way: \(sim.state())", sourceLocation: sourceLocation)
  }

  static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat? {
    sim.controller.indexByID[id].map { sim.controller.layout.heights[$0] }
  }

  /// The post being read kept its place to the geometry's noise, the end space covers the offset, and UIKit holds the
  /// layout's content height; with the mutant, the post moved.
  static func expectKept(
    _ anchor: CollectionTimelineController.Reference, in sim: ContainerSimulation,
    mutant: CollectionTimelineMutant?, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let controller = sim.controller
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
      let offset = sim.offset(of: anchor.id) ?? .nan
      #expect(
        abs(offset - anchor.offset) <= ContainerSimulation.geometryNoise, "\(sim.state())",
        sourceLocation: sourceLocation)
      #expect(controller.layout.endSpace > 0, "no end space: \(sim.state())", sourceLocation: sourceLocation)
      #expect(
        sim.collectionView.contentOffset.y <= controller.maximumOffsetY(contentHeight: controller.layout.contentHeight),
        sourceLocation: sourceLocation)
      #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight, sourceLocation: sourceLocation)
      expectEndOnThePixelGrid(in: sim, sourceLocation: sourceLocation)
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))",
        sourceLocation: sourceLocation)
    }
  }

  /// The content ends on the device's pixel grid, as every row does, and an offset on the grid that needs end space is
  /// the content's end: where UIKit returns a list that rests past it, so nothing moves when it does.
  static func expectEndOnThePixelGrid(in sim: ContainerSimulation, sourceLocation: SourceLocation = #_sourceLocation) {
    let controller = sim.controller
    let scale = sim.window.screen.scale
    let pixels = controller.layout.contentHeight * scale
    #expect(
      abs(pixels - pixels.rounded()) <= ContainerSimulation.geometryNoise * scale,
      "the content ends \(pixels - pixels.rounded()) px off the pixel grid: \(sim.state())",
      sourceLocation: sourceLocation)
    let offset = sim.collectionView.contentOffset.y
    guard controller.layout.endSpace > 0, abs(offset * scale - (offset * scale).rounded()) <= 1e-6 else { return }
    let end = controller.maximumOffsetY(contentHeight: controller.layout.contentHeight)
    #expect(
      abs(offset - end) <= ContainerSimulation.geometryNoise, "the offset rests \(end - offset) pt inside the end",
      sourceLocation: sourceLocation)
  }

  /// A single picture without `dim` at the end of the list, on screen below the post being read, learns that it is 3:1
  /// wide: its box loses about 170 pt of height, and the post being read stays.
  @Test(arguments: [nil, CollectionTimelineMutant.endShrinkClamped])
  func aPictureLearnedWideAtTheEndKeepsThePostBeingRead(mutant: CollectionTimelineMutant?) throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let row = HomeTimelineSource.rowID(last.id)
    #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())")
    let anchor = try #require(sim.controller.currentReference())
    #expect(anchor.id != row, "the picture's post is the one being read: \(sim.state())")
    let before = try #require(Self.height(row, in: sim))
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    let after = try #require(Self.height(row, in: sim))
    #expect(before - after > 100, "the box did not shrink: \(before) -> \(after)")
    Self.expectKept(anchor, in: sim, mutant: mutant)
    if mutant == nil {
      #expect(source.readingAnchor?.rowID == anchor.id, "the end space is no reading position")
    }
  }

  /// The same shrink while the list coasts at its end: held, then released when the momentum ends, with its end space.
  @Test(arguments: [nil, CollectionTimelineMutant.endShrinkClamped])
  func aPictureShrinkReleasedAtAFlingsEndKeepsThePostBeingRead(mutant: CollectionTimelineMutant?) throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let row = HomeTimelineSource.rowID(last.id)
    let anchor = try #require(sim.controller.currentReference())
    let before = try #require(Self.height(row, in: sim))
    let size = try Self.size(3_000, 1_000)
    sim.begin("coast at the end", moving: true)
    sim.momentum.isDecelerating = true
    sim.idle(2)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    #expect(Self.height(row, in: sim) == before, "the shrink applied during the momentum")
    sim.momentum.isDecelerating = false
    sim.step()
    sim.idle(3)
    #expect(try #require(Self.height(row, in: sim)) < before - 100, "the held shrink did not apply")
    Self.expectKept(anchor, in: sim, mutant: mutant)
  }

  /// The post being read and every post below it are deleted, shown by the pill's tap: the nearest post above takes
  /// the removed post's place (decision 0002, "Removed anchor") although the rows left end above the screen's bottom.
  /// UIKit clamps the offset into a shorter content at the next content size it applies, not at the removal's batch:
  /// here a picture far above learns its size afterwards, a compensated shrink that must not move the post either.
  @Test(arguments: [nil, CollectionTimelineMutant.endShrinkClamped])
  func removingThePostBeingReadAndThoseBelowAtTheEndKeepsItsPlace(mutant: CollectionTimelineMutant?) throws {
    let top = Fix.event(bob, 3_050, content: Self.picture)
    let source = start(first: [top], last: (0..<4).map { Fix.event(alice, 500 - 10 * Int64($0)) })
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let anchor = try #require(sim.controller.currentReference())
    let index = try #require(source.index(of: anchor.id))
    #expect(index > 0 && index < source.rowIDs.count - 1, "\(sim.state())")
    let removed = Array(source.rowIDs[index...])
    let survivor = source.rowIDs[index - 1]
    let events = removed.compactMap { id in source.post(id)?.id }
    #expect(events.count == removed.count)
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: events)]) }
    sim.idle(2)
    #expect(source.index(of: anchor.id) != nil, "the deletion did not wait while on screen")
    sim.step(userAction: true) { source.showWaitingChanges() }
    sim.idle(3)
    #expect(source.index(of: anchor.id) == nil && source.rowIDs.last == survivor, "\(sim.state())")
    let topRow = HomeTimelineSource.rowID(top.id)
    let topBefore = try #require(Self.height(topRow, in: sim))
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture above learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    #expect(try #require(Self.height(topRow, in: sim)) < topBefore - 100, "the picture above did not shrink")
    let kept = CollectionTimelineController.Reference(id: survivor, offset: anchor.offset)
    Self.expectKept(kept, in: sim, mutant: mutant)
  }

  /// A link card at the end of the list whose page names a picture without its size: the card takes the picture box at
  /// 1.91:1, then the picture loads at 4:1 and the box gets lower. The post being read stays.
  @Test(arguments: [nil, CollectionTimelineMutant.endShrinkClamped])
  func aLinkPictureLearnedWideAtTheEndKeepsThePostBeingRead(mutant: CollectionTimelineMutant?) throws {
    let last = Fix.event(bob, 100, content: "A page \(Self.page)")
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source, mutant: mutant)
    defer { sim.tearDown() }
    let row = HomeTimelineSource.rowID(last.id)
    sim.beginSetup("page read")
    sim.step { source.receive(resolved: [.preview(Self.page, LinkPreview(title: "T", image: Self.pageImage))]) }
    sim.idle(3)
    Self.toEnd(sim)
    #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())")
    let anchor = try #require(sim.controller.currentReference())
    let before = try #require(Self.height(row, in: sim))
    let size = try Self.size(4_000, 1_000)
    sim.begin("link picture learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.pageImage, size), .image(Self.pageImage, .preview)]) }
    sim.idle(3)
    #expect(try #require(Self.height(row, in: sim)) < before - 10, "the card did not shrink")
    Self.expectKept(anchor, in: sim, mutant: mutant)
  }

  /// After a shrink at the end, the user scrolls back up: the end space shrinks by what the content moved, never below
  /// what the offset needs, nothing moves but the scroll, and it is gone once the rows cover the screen.
  @Test func scrollingBackUpShrinksTheEndSpaceWithoutMovingThePost() throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    let controller = sim.controller
    var space = controller.layout.endSpace
    #expect(space > 100, "\(sim.state())")
    sim.begin("scroll back up", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<80 where space > 0 {
      sim.step(scroll: -8)
      let now = controller.layout.endSpace
      #expect(now <= space && now >= max(0, space - 8) - 1e-9, "the end space went \(space) -> \(now)")
      #expect(
        sim.collectionView.contentOffset.y <= controller.maximumOffsetY(contentHeight: controller.layout.contentHeight))
      #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight)
      Self.expectEndOnThePixelGrid(in: sim)
      space = now
    }
    sim.momentum.isTracking = false
    sim.idle(3)
    #expect(space == 0, "the end space stayed after the rows covered the screen: \(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// After a shrink at the end, an older page is appended below the last row: it covers the screen, the end space goes,
  /// and the post being read stays.
  @Test func anOlderPageAppendedTakesTheEndSpace() throws {
    let last = Fix.event(bob, 100, content: Self.picture)
    let source = start(last: [last])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    Self.toEnd(sim)
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture learned", moving: false)
    sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
    sim.idle(3)
    let anchor = try #require(sim.controller.currentReference())
    #expect(sim.controller.layout.endSpace > 100, "\(sim.state())")
    sim.begin("older page", moving: false)
    sim.step { source.receive((0..<6).map { Fix.event(alice, 90 - 10 * Int64($0)) }) }
    sim.idle(3)
    #expect(source.rowIDs.count == 37, "the older page was not appended: \(sim.state())")
    #expect(sim.controller.layout.endSpace == 0, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: anchor.id) ?? .nan) - anchor.offset) <= ContainerSimulation.geometryNoise)
  }
}
