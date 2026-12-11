import DebugTimelineWorld
import Foundation
import HomeTimeline
import ResolverCore

@testable import Astrenza

/// The resolvers in the home workload (decision 0002, "Resolvers"): the source sends its rows' jobs and the list's
/// motion to scripted resolvers (`WorkloadResolvers`), whose profiles reach the store and whose pictures, verdicts and
/// previews reach the source while the list is read, dragged and flung. Every frame is checked like the rest of the
/// workload, so a result that changes a row's height is an undeclared height change, and a job that starts while the
/// list already moved in the frame before breaks plan 4.5 c. Mobile data mode (R7) is on for the middle third of the
/// plan, with a tap on a box that waits for one.
extension HomeWorkloadSimulation {
  /// The rows draw the workload's pictures, and a box's tap reaches its resolvers, as in the app.
  func attachResolvers() {
    let resolvers = self.resolvers
    source.resolverFeed = resolvers
    source.pictureReady = { [images = resolvers.images] in images.image($0, $1) != nil }
    let display = ResolverDisplay.shared
    display.images = resolvers.images
    display.tap = { [weak resolvers] job in resolvers?.send(.tapped(job)) }
    if display.mobileData { source.setMobileData(true) }
  }

  /// The app's display as it was before the workload.
  func detachResolvers() {
    let display = ResolverDisplay.shared
    display.images = nil
    display.tap = nil
    display.mobileData = false
  }

  /// Inside a frame, before the world runs: the jobs due end, their profiles in the store, the rest to the source.
  func answerResolvers() {
    let results = resolvers.answer(until: worldTime, world: &world)
    if !results.isEmpty { source.receive(resolved: results) }
  }

  /// Whether the list moves (a drag, a momentum).
  var listMoves: Bool { sim.momentum.isTracking || sim.momentum.isDecelerating }

  /// After a frame: starts while the list moved are a violation.
  func checkResolverStarts(before started: Int) {
    let added = resolvers.tally.startedWhileMoving - started
    if added > 0 { sim.record(.resolvedWhileMoving, "\(added) resolver jobs started while the list moved") }
  }

  /// R7: mobile data mode for the middle third of the plan, and one tap on a box on screen that waits for it.
  func followMobileData() {
    let on = worldTime > HomeWorldPlan.duration / 3 && worldTime < HomeWorldPlan.duration * 2 / 3
    let display = ResolverDisplay.shared
    if on != display.mobileData {
      display.mobileData = on
      source.setMobileData(on)
    }
    guard on, resolvers.tally.tapped == 0 else { return }
    let rows = sim.visibleRows().map(\.rowID)
    let jobs = rows.compactMap(source.post).flatMap {
      $0.resolveJobs(ready: source.pictureReady, loadable: HomeTimelineSource.isLoadable)
    }
    let waiting = jobs.first { job in
      guard job.waitsForTapOnMobileData else { return false }
      if case .image(let url, let use) = job { return resolvers.images.image(url, use) == nil }
      return true
    }
    if let waiting { display.tap?(waiting) }
  }
}
