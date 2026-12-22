import CoreGraphics
import DebugTimelineWorld
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The profile workload's reader: seeded motions and the exercises (the bio, what waits, the end row, back to the top).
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

  /// A fling down the list (sometimes up), its deceleration and its end, on its own or by a touch; `coasting` runs in
  /// each frame of the deceleration, with the frame's number.
  func fling(direction: Double? = nil, coasting: (Int) -> Void = { _ in }) {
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
      let coasted = coastFrames
      frame(scroll: CGFloat(speed.rounded())) { coasting(coasted) }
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

  /// "more" or "less" asked while the list decelerates (the other tab's header shares the state): it waits for the
  /// momentum's end, then applies in the batch that releases the hold.
  func bioDuringMomentum() {
    guard case .profileHeader(let row) = source.row(ProfileListState.headerRowID)?.content,
      row.openedBio != nil || row.header.about.split(separator: "\n").count > TimelineLayoutPolicy.profileBioLines
    else { return fling() }
    let open = row.openedBio == nil
    let at = Int(motion.int64(in: 1...6))
    fling { coasted in
      guard coasted == at else { return }
      tally.bioDuringMomentum += 1
      if open { tally.bioOpens += 1 } else { tally.bioCloses += 1 }
      source.setBioOpen(open)
    }
  }

  /// A pull's request: every waiting late change applies now (a user action). Where its removals leave less content
  /// below the screen's top than the screen shows (the anchored post and the posts below it removed, near the end row),
  /// the container keeps the offset with end space, so the rows left stay where they are like anywhere else. The first
  /// one of a run sets that up: at the end of the list, with the two lowest posts on screen deleted.
  func showWaiting() {
    if tally.pillTapsAtTheEnd == 0 {
      dragToEnd(speed: 150)
      let lowest = sim.visibleRows().compactMap { source.post($0.rowID)?.id }.suffix(2)
      frame { source.receive([HomeFixtures.deletion(Self.author, World.epoch, of: Array(lowest))]) }
    }
    sim.begin("show waiting", moving: false)
    guard source.waitingLateCount > 0 else {
      frames(10)
      return
    }
    if removalsShortenTheContent() { tally.pillTapsAtTheEnd += 1 }
    tally.pillTaps += 1
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
  }

  /// A fast drag down to the end row, and its tap when a page failed or nothing older was found.
  func tapEnd() {
    if !onScreen(HomeTimelineSource.gapRowID) { dragToEnd(speed: 150) }
    sim.begin("end", moving: false)
    guard onScreen(HomeTimelineSource.gapRowID),
      case .end(let end) = source.row(HomeTimelineSource.gapRowID)?.content, end.isTappable,
      pageDue == nil
    else {
      frames(10)
      return
    }
    tally.endTaps += 1
    frame(userAction: true) { source.loadGap(HomeTimelineSource.gapRowID) }
    frames(10)
  }

  /// The waiting removals leave the rows too short for the offset, so the container needs end space to keep it (the
  /// inserts waiting with them ignored, which can only lengthen it).
  func removalsShortenTheContent() -> Bool {
    let removed = Set(
      source.changes.waitingLate.compactMap { waiting -> TimelineRowID? in
        guard case .remove(let id) = waiting.change else { return nil }
        return id
      })
    guard !removed.isEmpty else { return false }
    let heights = sim.controller.layout.heights
    let rows = source.rowIDs
    guard rows.count == heights.count else { return false }
    let removedHeight = zip(rows, heights).filter { removed.contains($0.0) }.reduce(0) { $0 + $1.1 }
    let view = sim.collectionView
    let rowsHeight = sim.controller.layout.top(of: sim.controller.layout.count)
    let bottom = rowsHeight - removedHeight + view.adjustedContentInset.bottom - view.bounds.height
    return view.contentOffset.y > bottom
  }

  /// The user's motion kept inside the content (no bounce: the simulation has none).
  func clamped(_ delta: CGFloat) -> CGFloat {
    let view = sim.collectionView
    let top = -view.adjustedContentInset.top
    let bottom = max(top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
    let target = min(max(view.contentOffset.y + delta, top), bottom)
    return (target - view.contentOffset.y).rounded()
  }

  func onScreen(_ id: TimelineRowID) -> Bool {
    sim.visibleRows().contains { $0.rowID == id }
  }
}
