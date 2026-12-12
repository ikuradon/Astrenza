import CoreGraphics
import TimelineSpikeKit

@testable import Astrenza

/// The profile workload's reader: seeded motions and the exercises (the bio, the pill, the end row, back to the top).
extension ProfileWorkloadSimulation {
  func read() {
    sim.begin("read", moving: false)
    frames(Int(motion.int64(in: 20...80)))
  }

  func drag() {
    sim.begin("drag", moving: true)
    sim.momentum.isTracking = true
    let speed = CGFloat(motion.int64(in: 2...14)) * (motion.int64(in: 0...2) == 0 ? -1 : 1)
    for _ in 0..<Int(motion.int64(in: 10...40)) { frame(scroll: speed) }
    sim.momentum.isTracking = false
    frames(4)
  }

  /// A fling down the list (sometimes up), its deceleration and its end, on its own or by a touch.
  func fling(direction: Double? = nil) {
    sim.begin("fling", moving: true)
    let direction = direction ?? (motion.int64(in: 0...2) == 0 ? -1 : 1)
    var speed = direction * Double(motion.int64(in: 25...60))
    sim.momentum.isTracking = true
    for _ in 0..<ScenarioSimulation.touchFrames { frame(scroll: CGFloat(speed)) }
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    let touchAt = motion.int64(in: 0...2) == 0 ? Int(motion.int64(in: 10...40)) : nil
    var coastFrames = 0
    while abs(speed) >= ScenarioSimulation.stopSpeed {
      if let touchAt, coastFrames >= touchAt { break }
      speed *= ScenarioSimulation.decay
      frame(scroll: CGFloat(speed.rounded()))
      coastFrames += 1
    }
    tally.momentums += 1
    if touchAt != nil {
      sim.momentum.isTracking = true
    } else {
      sim.momentum.isDecelerating = false
    }
    frame()
    sim.momentum.isDecelerating = false
    sim.momentum.isTracking = false
    frames(4)
  }

  /// Back to the header: a fast drag up to the list's top, then reading.
  func toTop() {
    dragToEnd(speed: -150)
    read()
  }

  /// A fast drag (`speed` points per frame) until the list cannot move further that way.
  func dragToEnd(speed: CGFloat) {
    sim.begin("drag to end", moving: true)
    sim.momentum.isTracking = true
    var steps = 0
    while clamped(speed) != 0, steps < 400 {
      frame(scroll: speed)
      steps += 1
    }
    sim.momentum.isTracking = false
    frames(4)
  }

  /// "more" (on a bio of more than four lines) or "less": a user action, so the change may move rows below the anchor.
  /// The list goes back to the header first; half of the times it then scrolls most of the header above the screen,
  /// so the next row is the anchor and the header changes above it.
  func tapBio() {
    if !onScreen(ProfileListState.headerRowID) { toTop() }
    if motion.int64(in: 0...1) == 0, let height = sim.controller.layout.heights.first {
      sim.begin("bio drag", moving: true)
      sim.momentum.isTracking = true
      let target = height * CGFloat(motion.int64(in: 55...75)) / 100
      var moved: CGFloat = 0
      while moved < target {
        let step = min(12, target - moved)
        frame(scroll: step)
        moved += step
      }
      sim.momentum.isTracking = false
      frames(4)
    }
    sim.begin("bio", moving: false)
    guard case .profileHeader(let row) = source.row(ProfileListState.headerRowID)?.content,
      onScreen(ProfileListState.headerRowID),
      row.openedBio != nil || row.header.about.split(separator: "\n").count > TimelineLayoutPolicy.profileBioLines
    else {
      frames(10)
      return
    }
    let open = row.openedBio == nil
    if open { tally.bioOpens += 1 } else { tally.bioCloses += 1 }
    frame(userAction: true) { source.setBioOpen(open) }
    frames(20)
  }

  /// The pill's tap: every waiting late change applies now (a user action). Not while the end row is on screen: a
  /// tap there that removes the anchored post and every post below it leaves no row to keep in its place but the end
  /// row, and the content ends below it, so UIKit clamps the offset into the shorter content and the end row moves
  /// down to the screen's bottom. That limit is the container's at the end of any list (Home's end row included), not
  /// a rule of the profile list.
  func tapPill() {
    sim.begin("pill", moving: false)
    guard source.waitingLateCount > 0, !onScreen(HomeTimelineSource.gapRowID) else {
      frames(10)
      return
    }
    tally.pillTaps += 1
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
  }

  /// The end row's tap when it is tappable, after a fast drag down to it.
  func tapEnd() {
    if !onScreen(HomeTimelineSource.gapRowID) { dragToEnd(speed: 150) }
    sim.begin("end", moving: false)
    guard onScreen(HomeTimelineSource.gapRowID),
      case .profileEnd(let end) = source.row(HomeTimelineSource.gapRowID)?.content, end.isTappable,
      pageDue == nil
    else {
      frames(10)
      return
    }
    pagesAsked += 1
    tally.endTaps += 1
    frame(userAction: true) { source.loadGap(HomeTimelineSource.gapRowID) }
    frames(10)
  }

  func onScreen(_ id: TimelineRowID) -> Bool {
    sim.visibleRows().contains { $0.rowID == id }
  }
}
