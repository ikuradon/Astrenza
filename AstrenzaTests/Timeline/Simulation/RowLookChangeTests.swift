import HomeTimeline
import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The spacing, the picture size and the buttons chosen under "Display" (docs/spec.md) change how high the rows of Home
/// are, and never where the post being read stands: as a change of the text size, at rest and while the list coasts.
@MainActor
@Suite(.serialized)
struct RowLookChangeTests {
  private nonisolated static let looks = [
    RowLook(density: .compact, pictures: .small), RowLook(density: .roomy, pictures: .medium),
    RowLook(density: .normal, pictures: .small), RowLook(buttons: .hidden),
  ]

  /// Home with every kind of row, read somewhere in the middle.
  private static func home() -> ContainerSimulation {
    let author = HomeFixtures.key(1)
    let source = HomeTimelineSource(authors: [author])
    source.start((0..<12).flatMap { HomeFixtures.everyKind(author, from: 100_000 - Int64($0) * 100) }, cut: true)
    let sim = ContainerSimulation(home: source)
    sim.idle(3)
    let read = sim.controller.ids[40]
    source.requestRestore(TimelineAnchor(rowID: read, offset: 40), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    return sim
  }

  @Test(arguments: looks)
  func thePostBeingReadStays(look: RowLook) throws {
    let sim = Self.home()
    defer { sim.tearDown() }
    let before = try #require(sim.topAnchor())
    let heights = sim.measuredHeights()
    sim.begin("another look", moving: false)
    sim.step { sim.controller.update(dynamicTypeSize: .large, look: look, activation: .none) }
    sim.idle(5)
    let after = try #require(sim.visibleRows().first { $0.rowID == before.frame.rowID })
    #expect(abs(after.minY - before.frame.minY) < 1e-6, "it moved by \(after.minY - before.frame.minY) pt")
    #expect(sim.measuredHeights() != heights, "the look changed nothing")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The spacing counts in a post that is opened too; its pictures stay as large as they get, and its buttons stay.
  @Test func theOpenedPostFollowsTheSpacingAlone() throws {
    let url = HomeMediaViewTests.urls[0]
    let post = try HomeMediaViewTests.post(url, tags: [["imeta", "url \(url)", "dim 1600x900"]])
    let place = PostThreadPlace(entry: PostThread.Entry(id: post.id), post: post)
    let row = TimelineRowModel(
      id: TimelineRowID(post.id.hex), content: .thread(.opened(place, isReply: false, .whole)))
    func height(_ look: RowLook) -> CGFloat {
      RowHeightCache(key: .init(dynamicTypeSize: .large, look: look, width: 402), scale: 3).measure(row)
    }
    let normal = height(RowLook())
    #expect(height(RowLook(density: .compact)) < normal - 5)
    #expect(height(RowLook(density: .roomy)) > normal + 5)
    #expect(height(RowLook(pictures: .small)) == normal && height(RowLook(buttons: .hidden)) == normal)
  }

  @Test func whileTheListCoastsItWaitsForTheStop() {
    let sim = Self.home()
    defer { sim.tearDown() }
    let controller = sim.controller
    let look = Self.looks[0]
    sim.begin("another look while coasting", moving: true)
    sim.momentum.isDecelerating = true
    sim.step(scroll: 2) { controller.update(dynamicTypeSize: .large, look: look, activation: .none) }
    #expect(controller.heldRebuild?.look == look, "the rebuild was not held")
    let heights = sim.measuredHeights()
    for _ in 0..<15 { sim.step(scroll: 2) }
    #expect(sim.measuredHeights() == heights, "rows resized while decelerating")
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(controller.heldRebuild == nil && controller.look == look && controller.heightCache?.key.look == look)
    sim.idle(5)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }
}
