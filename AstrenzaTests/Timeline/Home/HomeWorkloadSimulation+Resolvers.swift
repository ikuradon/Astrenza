import DebugTimelineWorld
import Foundation
import HomeTimeline
import ResolverCore
import TimelineSpikeKit

@testable import Astrenza

/// The resolvers in the home workload (decision 0002, "Resolvers"): the source sends its rows' jobs and the list's
/// motion to scripted resolvers (`WorkloadResolvers`), whose profiles reach the store and whose pictures, verdicts and
/// previews reach the source while the list is read, dragged and flung. Every frame is checked like the rest of the
/// workload, so a result that changes a row's height is an undeclared height change, and a job that starts while the
/// list already moved in the frame before breaks plan 4.5 c. Mobile data mode (R7) is on from the launch for the first
/// third of the plan in odd seeds, and for the middle third in even ones, with a tap on a box that waits for one.
extension HomeWorkloadSimulation {
  /// The rows draw the workload's pictures, and a box's tap reaches its resolvers, as in the app.
  func attachResolvers() {
    let resolvers = self.resolvers
    let display = ResolverDisplay.shared
    display.mobileData = mobileDataNow
    source.setMobileData(display.mobileData)
    source.resolverFeed = resolvers
    source.pictureReady = { [images = resolvers.images] in images.image($0, $1) != nil }
    display.images = resolvers.images
    display.tap = { [weak resolvers] job in resolvers?.send(.tapped(job)) }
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

  /// R7: whether mobile data mode is on now. From the launch, the resolvers hear it before the first window and the
  /// rows on screen wait for a tap; turned on later, the rows on screen have mostly loaded already.
  var mobileDataNow: Bool {
    let third = HomeWorldPlan.duration / 3
    return seed % 2 == 1 ? worldTime < third : worldTime > third && worldTime < third * 2
  }

  /// How long before mobile data mode ends, from the launch, the list scrolls to a box that waits for a tap.
  static let waitingBoxLead: Int64 = 10_000

  /// R7: mobile data mode when `mobileDataNow`, and one tap on a box on screen that waits for it. With the mode on from
  /// the launch (odd seeds), when no such box came on screen by `waitingBoxLead` before the mode ends, the list
  /// scrolls to the nearest row with one, picked from the live list, and taps it: which rows the reading shows follows
  /// the OS's text layout.
  func followMobileData() {
    let on = mobileDataNow
    let display = ResolverDisplay.shared
    if on != display.mobileData {
      display.mobileData = on
      source.setMobileData(on)
    }
    guard on, resolvers.tally.tapped == 0 else { return }
    if let waiting = waitingBox(in: sim.visibleRows().map(\.rowID)) {
      display.tap?(waiting)
      return
    }
    guard seed % 2 == 1, !scrolledToWaitingBox,
      worldTime >= HomeWorldPlan.duration / 3 - Self.waitingBoxLead
    else { return }
    scrolledToWaitingBox = true
    let ids = source.rowIDs
    let shown = Set(sim.visibleRows().map(\.rowID))
    let reading = ids.firstIndex { shown.contains($0) } ?? 0
    let nearest = ids.indices.filter { waitingBox(in: [ids[$0]]) != nil }.min { abs($0 - reading) < abs($1 - reading) }
    guard let nearest else {
      sim.record(.workloadMissing, "no row has a box that waits for a tap in mobile data mode")
      return
    }
    sim.begin("mobile-data-scroll", moving: true)
    scroll(ids[nearest], to: .onScreen)
    sim.begin("mobile-data-tap", moving: false)
    frames(4)
    if let waiting = waitingBox(in: sim.visibleRows().map(\.rowID)) {
      display.tap?(waiting)
    } else {
      sim.record(.workloadMissing, "the row scrolled on screen has no box that waits for a tap")
    }
  }

  /// The first job of `rows` whose box shows its load button in mobile data mode: a media or link preview picture not
  /// in the cache's memory (the workload has no disk, so one whose cache-only read ran has missed the cache), or a link
  /// page not read yet.
  private func waitingBox(in rows: [TimelineRowID]) -> ResolveJob? {
    let jobs = rows.compactMap(source.post).flatMap {
      $0.resolveJobs(ready: source.pictureReady, loadable: HomeTimelineSource.isLoadable)
    }
    return jobs.first { job in
      switch job {
      case .preview: true
      case .image(let url, let use) where use != .avatar && use != .emoji: resolvers.images.image(url, use) == nil
      default: false
      }
    }
  }
}
