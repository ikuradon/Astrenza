import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// MARK: Unread badge and relaunch (UX-2)

extension HomeWorkloadSimulation {
  /// Every frame: "N new" never exceeds the unread count; and once the list reported a post as the reading position
  /// (with no restored row holding), no post at or below it is unread outside the unread range: the unread posts are at
  /// most the posts above it, the top posts held, the span's stored posts newer than the read marker and the unread
  /// range's stored posts. A count that ignores reading up fails it once the reader reads up.
  func checkUnread() {
    let unread = source.unreadCount
    let new = source.newPostsCount
    if new > unread { sim.record(.unreadMiscounted, "\(new) new, \(unread) unread") }
    guard sim.controller.restoredReference == nil, let anchor = source.readingAnchor,
      Self.isPostRow(anchor.rowID), let index = source.index(of: anchor.rowID)
    else { return }
    let above = source.rowIDs[..<index].filter(Self.isPostRow).count
    let held = Set(source.changes.held.flatMap(\.work.ids)).filter {
      source.materializer.post($0) != nil && source.index(of: HomeTimelineSource.rowID($0)) == nil
    }.count
    // The span's stored posts newer than the marker are unread too, wherever the reader is.
    let span = storedSpanPosts(newerThan: source.unread.marker)
    let range = storedRangePosts()
    if unread > above + held + span + range {
      sim.record(
        .unreadMiscounted,
        "\(unread) unread, \(above) posts above the reading position, \(held) held, \(span) in the span, "
          + "\(range) in the unread range")
    }
  }

  /// A home author posts a note newer than every accepted post (a top insert).
  private func postNew(_ label: String) {
    let now = World.epoch + worldTime / 1000
    let createdAt = max(now + 1, (source.materializer.order.first?.createdAt ?? now) + 1)
    world.publish(HomeWorldPlan.authors[0].sign(createdAt: createdAt, kind: 1, content: "\(label) \(createdAt)"))
  }

  /// The unread badge's tap mid-fling: the reader is down the list with posts above it, a new post arrives and is held
  /// while the list decelerates, and the reader taps the badge. The tap ends the momentum; in the next frame the held
  /// posts show and the newest post is at the top of the list (one batch), and nothing is unread or new.
  func jumpExercise() {
    sim.begin("badge reader down", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<30 { frame(scroll: 40) }
    sim.momentum.isTracking = false
    sim.begin("badge fling", moving: true)
    var speed = 30.0
    sim.momentum.isDecelerating = true
    postNew("exercise badge")
    var coast = 0
    while coast < 90, !source.changes.holdsStructure || coast < 10 {
      speed = max(speed * ScenarioSimulation.decay, ScenarioSimulation.stopSpeed)
      frame(scroll: CGFloat(speed.rounded()))
      coast += 1
    }
    let held = source.changes.held.flatMap(\.work.ids)
    source.jumpToNewest()
    sim.beginSetup("jump")
    frame()
    tally.jumps += 1
    tally.jumpHeld += held.count
    let first = source.rowIDs.first
    let problems = [
      sim.momentum.isDecelerating ? "the momentum did not end" : nil,
      source.changes.heldCount == 0 ? nil : "\(source.changes.heldCount) still held",
      held.allSatisfy({
        source.index(of: HomeTimelineSource.rowID($0)) != nil || source.post(HomeTimelineSource.rowID($0)) == nil
      })
        ? nil : "a held post is not shown",
      sim.frameBatches.count == 1 ? nil : "\(sim.frameBatches.count) batches in the jump frame",
      first.flatMap { sim.offset(of: $0) }.map { abs($0) <= ContainerSimulation.threshold } == true
        ? nil
        : "the newest post is at \(first.flatMap { sim.offset(of: $0) }.map { ContainerSimulation.format(Double($0)) } ?? "none")",
      source.unreadCount == 0 && source.newPostsCount == 0
        ? nil : "\(source.unreadCount) unread, \(source.newPostsCount) new after the jump",
    ].compactMap { $0 }
    if !problems.isEmpty { sim.record(.jumpMissed, problems.joined(separator: "; ")) }
    sim.begin("after jump", moving: false)
    frames(20)
  }

  /// Relaunch: the reader stops down the list, more posts than the window reads above it are stored while the app is
  /// away, and the position the source would save is restored in a new source and container from the same store, read
  /// as the app's launch reads it (`HomeStoreReads.restoringWindow`), with the scan row between the newest page and the
  /// posts around the saved one. The saved post must land at its saved offset within 1 pt, and stay there as the
  /// pinned row while a new post applies above it and profiles resolve, until the reader's first touch.
  func relaunchExercise() throws {
    sim.begin("relaunch reader down", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<Int(motion.int64(in: 10...40)) { frame(scroll: 37) }
    sim.momentum.isTracking = false
    sim.begin("relaunch reader rests", moving: false)
    // A post arrives while the reader rests down the list: at least one post is unread when the position is saved.
    postNew("exercise relaunch unread")
    frames(10)
    if source.unreadCount == 0 { sim.record(.workloadMissing, "no post unread before the relaunch") }
    guard let saved = source.savedPosition else {
      sim.record(.restoreMissed, "no reading position to save")
      return
    }
    storeWhileAway()
    relaunch(try HomeStoreReads.restoringWindow(world.store, authors: HomeWorld.follows, saved: saved))
    tally.relaunchSpan = source.materializer.shape.span?.total ?? 0
    let row = HomeTimelineSource.rowID(saved.post)
    guard let offset = sim.offset(of: row) else {
      sim.record(.restoreMissed, "\(row.rawValue.prefix(8)) not shown after the relaunch")
      return
    }
    let error = Double(offset) - saved.offset
    tally.restoreError = error
    if abs(error) > Double(ContainerSimulation.threshold) {
      sim.record(.restoreMissed, "\(row.rawValue.prefix(8)) off by \(ContainerSimulation.format(error)) pt")
    }
    checkRestoredUnread(saved)
    pinThroughChanges(row)
  }

  /// Right after the relaunch, the unread posts are exactly the stored home posts above the saved read marker, or
  /// above the saved post when it is shown higher (it was the reading position): the shown posts above it and the
  /// span's posts the window did not read; no more, and no fewer (a list that reported its top before the restore
  /// landed reads them all).
  private func checkRestoredUnread(_ saved: HomeSavedPosition) {
    let restored = source.post(HomeTimelineSource.rowID(saved.post))?.order
    guard let marker = [saved.marker, restored].compactMap({ $0 }).min() else { return }
    let shown = source.rowIDs.compactMap { source.post($0)?.order }.filter { $0 < marker }.count
    let expected = shown + storedSpanPosts(newerThan: marker)
    tally.restoredUnread = source.unreadCount
    if source.unreadCount != expected {
      sim.record(.unreadMiscounted, "\(source.unreadCount) unread after the relaunch, \(expected) above the marker")
    }
  }

  /// Restore, then a top insert and resolves: the restored row stays pinned (the container's restored reference, which
  /// may differ from the R6 pick) until the first touch, and holds no more after it.
  private func pinThroughChanges(_ row: TimelineRowID) {
    sim.begin("relaunchRestore", pinning: row)
    postNew("exercise relaunch")
    let authors = Set(sim.visibleRows().compactMap { source.post($0.rowID)?.author }).sorted { $0.hex < $1.hex }
    for signer in authors.compactMap({ HomeWorld.signer(of: $0) }) {
      let createdAt = World.epoch + worldTime / 1000 + 1
      world.publish(signer.sign(createdAt: createdAt, kind: 0, content: "{\"name\":\"relaunch \(createdAt)\"}"))
    }
    for _ in 0..<60 {
      frame()
      if sim.controller.restoredReference?.id == row { tally.restorePinnedFrames += 1 }
    }
    if sim.controller.restoredReference?.id != row {
      sim.record(.restoreMissed, "the restored row stopped holding before the first touch")
    }
    sim.begin("relaunch first touch", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<10 { frame(scroll: -12) }
    sim.momentum.isTracking = false
    if sim.controller.restoredReference != nil {
      sim.record(.restoreMissed, "the restored row still holds after the first touch")
    }
    frames(4)
  }
}
