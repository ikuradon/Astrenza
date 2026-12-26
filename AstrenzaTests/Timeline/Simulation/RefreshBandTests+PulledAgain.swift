import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A finger that takes the list again while the planet of its first pull turns (docs/spec.md, "A pull").
extension RefreshBandTests {
  /// What arrives waits as in the first pull, and the refresh ends once it has applied.
  @Test func whatArrivesWhileAFingerPullsAgainWaitsUntilTheListStandsStill() throws {
    let sim = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    sim.begin("pulled again", moving: true)
    sim.momentum.isTracking = true
    for step in 0..<6 {
      sim.step(scroll: -5, before: { if step == 2 { store.enqueue(.insertAtTop(count: 3), request: 1) } })
    }
    store.isRefreshing = false
    sim.step(scroll: -5)
    #expect(store.rows.count == rows && sim.band > 0, "applied under the finger: \(sim.state())")
    sim.momentum.isTracking = false
    sim.controller.pull?.lifted()
    sim.bounceToTop()
    #expect(store.rows.count == rows, "applied during the bounce: \(sim.state())")
    sim.idle(5)
    #expect(store.rows.count == rows + 3 && store.rows[3].id == first)
    #expect(sim.band == 0, "the refresh did not end")
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset - ListPull.band) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// UIKit places a list under a finger by how far it stands beyond its inset. So a refresh that ends without anything
  /// new leaves the band as long as the finger has the list there, drawn further (-) or partly back, and the list goes
  /// to its top from the lift.
  @Test(arguments: [-20, 0, 30])
  func aRefreshThatEndsUnderAFingerLeavesTheBandUntilTheLift(way: Int) throws {
    let sim = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    sim.begin("held", moving: true)
    sim.momentum.isTracking = true
    sim.step(scroll: CGFloat(way))
    store.isRefreshing = false
    for _ in 0..<3 { sim.step() }
    #expect(sim.band == ListPull.band, "the band went under the finger")
    sim.momentum.isTracking = false
    sim.controller.pull?.lifted()
    if way < 0 {
      sim.bounceToTop()
    } else {
      sim.step()
      #expect(sim.band == 0, "the refresh did not end")
      sim.closeRefreshBand()
    }
    sim.idle(5)
    #expect(sim.band == 0 && !sim.controller.momentum.isHolding)
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset) <= ContainerSimulation.threshold, "not back at the top: \(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }
}
