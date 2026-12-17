import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The end space at a momentum's end (decision 0002, "End of a list").
extension EndSpaceTests {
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
}
