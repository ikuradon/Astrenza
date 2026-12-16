import DebugTimelineWorld
import HomeTimeline
import NostrKit
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

// MARK: The newest removal exercise

extension HomeWorkloadSimulation {
  /// The reader scrolls to the top; the newest post's author deletes it (the removal waits on screen under R11), then
  /// a post lands between it and the next post: it waits under R11 too, since the removed row is still shown.
  ///
  /// The exercise needs the two newest shown posts to be the two newest accepted posts (none waits between them), at
  /// least 2 s apart (room for the post between), the newest by a home author and on screen. Which posts are there depends on the
  /// frames the reader took so far, so on the row layout of the device (its screen and OS version): when they are not,
  /// a home author first posts a note 2 s newer than every accepted post; it applies as a top insert, and the reader
  /// scrolls to the top again. Both changes must wait on screen, else the run records a violation.
  func newestRemovalExercise() {
    var newest = newestTwo()
    for _ in 0..<5 where newest == nil { newest = postNewest() }
    guard let shown = newest, let signer = HomeWorld.signer(of: shown[0].author) else { return }
    let now = World.epoch + worldTime / 1000
    world.publish(signer.sign(createdAt: now + 1, kind: 5, tags: [["e", shown[0].id.hex]], content: "exercise"))
    for _ in 0..<60 where !source.materializer.isRemoved(shown[0].id) { frame() }
    let removal = HomeLateChange.remove(HomeTimelineSource.rowID(shown[0].id))
    let removalWaits = source.changes.waitingLate.contains { $0.change == removal }
    let between = signer.sign(
      createdAt: shown[1].order.createdAt + 1, kind: 1, content: "exercise between \(shown[1].order.createdAt)")
    world.storeLate(between)
    frames(20)
    let betweenWaits = source.changes.waitingLate.contains {
      if case .insert(between.id, _) = $0.change { return true }
      return false
    }
    // The exercise proves something only when both changes wait on screen.
    guard removalWaits, betweenWaits else {
      sim.record(
        .workloadMissing,
        "newest removal exercise: removal waited \(removalWaits), post between waited \(betweenWaits)")
      return
    }
    tally.newestRemovalExercises += 1
  }

  /// Scrolls to the top, then returns the two newest shown posts when they are the two newest accepted posts, at least
  /// 2 s apart, the newest one's author is a home author, and the newest one is on screen (a top insert that applied
  /// after the scroll sits above the viewport, where its removal would not wait).
  private func newestTwo() -> [HomePost]? {
    sim.begin("to top", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<60 where sim.collectionView.contentOffset.y > -sim.collectionView.adjustedContentInset.top {
      frame(scroll: -400)
    }
    sim.momentum.isTracking = false
    sim.begin("newest removal", moving: false)
    frames(4)
    let shown = source.rowIDs.prefix(2).compactMap { source.post($0) }
    guard shown.count == 2, source.materializer.order.prefix(2).elementsEqual(shown.map(\.order)),
      shown[0].order.createdAt - shown[1].order.createdAt >= 2,
      HomeWorld.signer(of: shown[0].author) != nil,
      sim.visibleRows().contains(where: { $0.rowID == HomeTimelineSource.rowID(shown[0].id) })
    else { return nil }
    return shown
  }

  /// A home author (on the relay reachable from the start) posts a note 2 s newer than every accepted post; once it
  /// applied on top, the reader scrolls to the top again.
  private func postNewest() -> [HomePost]? {
    sim.begin("newest post", moving: false)
    let now = World.epoch + worldTime / 1000
    let createdAt = max(now + 1, (source.materializer.order.first?.createdAt ?? now) + 2)
    let note = HomeWorldPlan.authors[0].sign(createdAt: createdAt, kind: 1, content: "exercise newest \(createdAt)")
    world.publish(note)
    let row = HomeTimelineSource.rowID(note.id)
    for _ in 0..<60 where source.index(of: row) == nil { frame() }
    return newestTwo()
  }
}
