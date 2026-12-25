import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A list shorter than the screen (decision 0002, "End of a list"): the screen reaches below its last row at every
/// offset, but its top is an offset the rows allow, so a change there needs no end space, and UIKit's content size
/// stays the rows' height: a change below the row being read at rest, and an older post appended while the list coasts
/// (not held), when the trim waits for the momentum's end.
extension EndSpaceTests {
  /// A list shape the app shows that can be shorter than the screen.
  enum ShortList: String, CaseIterable, Sendable {
    /// A home list whose window is open: its posts alone.
    case openHome
    /// A home list whose first page was cut: its window closes with a gap row.
    case closedHome
    /// A profile list: its header, the author's posts, its end row.
    case profile
  }

  /// A list of `shape` over `events`, at rest at its top.
  func shortSetUp(
    _ shape: ShortList, events: [Event], windowSize: CGSize = ContainerSimulation.windowSize
  ) -> (HomeTimelineSource, ContainerSimulation) {
    let source: HomeTimelineSource
    switch shape {
    case .openHome:
      source = HomeTimelineSource(authors: [alice, bob])
      source.start(events, cut: false)
      source.tick(now: 1)
    case .closedHome: source = closingSource(.closedHome, events: events)
    case .profile: source = closingSource(.profile, events: events)
    }
    let sim = ContainerSimulation(home: source, windowSize: windowSize)
    sim.idle(3)
    return (source, sim)
  }

  /// The list is shorter than the screen (its top is the largest offset its rows allow) and rests at its top.
  static func expectShortAtTop(_ sim: ContainerSimulation, sourceLocation: SourceLocation = #_sourceLocation) {
    let controller = sim.controller
    let top = -sim.collectionView.adjustedContentInset.top
    #expect(
      controller.maximumOffsetY(contentHeight: controller.layout.top(of: controller.layout.count)) == top,
      "the list is not shorter than the screen: \(sim.state())", sourceLocation: sourceLocation)
    #expect(sim.collectionView.contentOffset.y == top, "not at the top: \(sim.state())", sourceLocation: sourceLocation)
  }

  /// The content heights UIKit holds while `body` runs, in the order it takes them.
  static func contentHeights(of sim: ContainerSimulation, during body: () -> Void) -> [CGFloat] {
    let recorder = ContentHeightRecorder()
    let observation = sim.collectionView.observe(\.contentSize, options: [.new]) { view, _ in
      MainActor.assumeIsolated { recorder.heights.append(view.contentSize.height) }
    }
    body()
    observation.invalidate()
    return recorder.heights
  }

  /// A picture below the row being read (a post, or a profile's header), in a list shorter than the screen at rest at its
  /// top, learns that it is 3:1 wide: its row gets lower, and UIKit is never given more content than the rows'.
  @Test(arguments: ShortList.allCases)
  func aShortListAtRestGetsNoEndSpaceFromAChangeBelowTheRowBeingRead(shape: ShortList) throws {
    let picture = Fix.event(alice, 200, content: Self.picture)
    // A profile's header is about as tall as a post with its picture box: the post above would fill the screen, and
    // with the end row the two are shorter than the largest iPhone's only.
    let (source, sim) =
      shape == .profile
      ? shortSetUp(shape, events: [picture], windowSize: ContainerSimulation.largeWindowSize)
      : shortSetUp(shape, events: [Fix.event(alice, 300), picture])
    defer { sim.tearDown() }
    Self.expectShortAtTop(sim)
    let row = HomeTimelineSource.rowID(picture.id)
    let anchor = try #require(sim.controller.currentReference())
    let rowIDs = source.rowIDs
    #expect(
      (rowIDs.firstIndex(of: anchor.id) ?? .max) < (rowIDs.firstIndex(of: row) ?? -1),
      "the picture is not below the row being read: \(sim.state())")
    let before = try #require(Self.height(row, in: sim))
    let rowsBefore = sim.controller.layout.top(of: sim.controller.layout.count)
    let size = try Self.size(3_000, 1_000)
    sim.begin("picture learned", moving: false)
    let heights = Self.contentHeights(of: sim) {
      sim.step { source.receive(resolved: [.pictureSize(Self.picture, size), .image(Self.picture, .media)]) }
      sim.idle(3)
    }
    let controller = sim.controller
    let rows = controller.layout.top(of: controller.layout.count)
    #expect(try #require(Self.height(row, in: sim)) < before - 100, "the box did not shrink: \(sim.state())")
    #expect(!heights.isEmpty, "UIKit took no content height from the shrink")
    #expect(
      heights.allSatisfy { $0 <= rowsBefore + ContainerSimulation.geometryNoise },
      "UIKit was given more content than the rows: \(heights), rows \(rowsBefore) -> \(rows)")
    #expect(controller.layout.endSpace == 0, "\(sim.state())")
    #expect(sim.collectionView.contentSize.height == rows, "\(sim.state())")
    Self.expectShortAtTop(sim)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: anchor.id) ?? .nan) - anchor.offset) <= ContainerSimulation.geometryNoise)
  }

  /// An older post is appended below the last post of a list shorter than the screen while it coasts at its top: the
  /// append is not held and the trim waits for the momentum's end, yet no end space comes with it, so UIKit's content
  /// size stays the rows' height through the coast. A closed home window takes no older post.
  @Test(arguments: [ShortList.openHome, .profile])
  func aShortListCoastingGetsNoEndSpaceFromAnOlderPostAppended(shape: ShortList) throws {
    let (source, sim) = shortSetUp(shape, events: [Fix.event(alice, 300)])
    defer { sim.tearDown() }
    sim.allowsAppendsWhileDecelerating = true
    Self.expectShortAtTop(sim)
    let anchor = try #require(sim.controller.currentReference())
    let older = Fix.event(alice, 50)
    let controller = sim.controller
    sim.begin("coast at the top", moving: true)
    sim.momentum.isDecelerating = true
    sim.idle(2)
    let heights = Self.contentHeights(of: sim) {
      sim.step { source.receive([older]) }
      sim.idle(3)
    }
    let rows = controller.layout.top(of: controller.layout.count)
    #expect(source.rowIDs.contains(HomeTimelineSource.rowID(older.id)), "not appended in the coast: \(sim.state())")
    #expect(!heights.isEmpty, "UIKit took no content height from the append")
    #expect(heights.allSatisfy { $0 <= rows + ContainerSimulation.geometryNoise }, "\(heights), rows \(rows)")
    #expect(controller.layout.endSpace == 0, "end space through the coast: \(sim.state())")
    #expect(sim.collectionView.contentSize.height == rows, "\(sim.state())")
    sim.momentum.isDecelerating = false
    sim.step()
    sim.idle(3)
    #expect(controller.layout.endSpace == 0, "\(sim.state())")
    Self.expectShortAtTop(sim)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    #expect(abs((sim.offset(of: anchor.id) ?? .nan) - anchor.offset) <= ContainerSimulation.geometryNoise)
  }
}

/// The content heights a key-value observation of UIKit's content size saw.
@MainActor
private final class ContentHeightRecorder {
  var heights: [CGFloat] = []
}
