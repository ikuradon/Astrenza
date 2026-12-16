import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Top inserts and gap loads wait while the list decelerates (decision 0002 "Hold") and apply, compensated, in
/// the release batch of the frame the momentum ends. Run in the frame-stepped container simulation (seed 1,
/// resolves off, so only the scripted changes move rows); the simulation records any insert or removal in a
/// decelerating frame (`structureChangedWhileDecelerating`) and checks the pinned anchor on every frame.
@MainActor
@Suite(.serialized)
struct InsertHoldTests {
  /// A gap load enqueued while the list coasts past the post below the gap waits; the list stops and the gap
  /// fill applies in one release batch, with the anchor within 1 pt.
  @Test(arguments: [nil, CollectionTimelineMutant.insertsNotHeld])
  func gapLoadWhileCoastingWaitsForTheStop(mutant: CollectionTimelineMutant?) throws {
    let sim = ContainerSimulation(seed: 1, mutant: mutant) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let store = sim.store
    let gap = try #require(store.gapID)
    let survivor = try #require(store.index(of: gap).map { store.rows[$0 + 1].id })
    store.requestRestore(TimelineAnchor(rowID: survivor, offset: 200), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    let rowCount = store.rows.count
    sim.begin("gap load while coasting", moving: true)
    sim.momentum.isDecelerating = true
    sim.step(scroll: 2) { store.enqueue(.loadGap(gap, count: 30), request: 1) }
    for _ in 0..<20 { sim.step(scroll: 2) }
    let gapWhileCoasting = store.gapID
    let releases = store.holdLog.releases.count
    sim.momentum.isDecelerating = false
    sim.step()
    let release = store.holdLog.releases.dropFirst(releases).first
    let batch = sim.frameBatches.first
    sim.idle(10)
    if mutant == nil {
      #expect(gapWhileCoasting == gap, "the gap loaded mid-deceleration")
      #expect(release?.reason == .stopped && release?.rowIDs == [gap])
      #expect(sim.frameBatches.count <= 1 && batch?.removedIDs == [gap] && batch?.insertedIDs.count == 30)
      #expect(store.gapID == nil && store.rows.count == rowCount + 29)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(gapWhileCoasting == nil, "the mutant held the gap load")
      #expect(
        sim.violations.contains { $0.kind == .structureChangedWhileDecelerating },
        "\(sim.violations.map(\.description))")
    }
  }

  /// An upward fling (content moves down) that reaches the top of the list while a top insert is held: the
  /// list stops at the rows it had, and the insert applies at the stop, compensated, above the anchor (the
  /// first row, at the ruler); the anchor stays within 1 pt. The "N new" count is not held: it counts the new
  /// rows while they are held, and the release does not count them again.
  @Test func upwardFlingThatReachesTheTopAppliesHeldInsertsAtTheStop() {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    store.requestRestore(TimelineAnchor(rowID: store.rows[3].id, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    let collectionView = sim.collectionView
    let topOffset = -collectionView.adjustedContentInset.top
    sim.begin("upward fling to the top", moving: true)
    sim.momentum.isDecelerating = true
    let scale = sim.window.screen.scale
    var speed: CGFloat = 80
    var frame = 0
    var reachedTop: Int?
    while frame < 120 {
      // Content moves down by the decaying step (whole device pixels), clamped at the top (the list stops there).
      let step = max(-(speed * scale).rounded() / scale, topOffset - collectionView.contentOffset.y)
      sim.step(scroll: step) {
        if frame == 4 { store.enqueue(.insertAtTop(count: 4), request: 1) }
      }
      if reachedTop == nil && collectionView.contentOffset.y <= topOffset + 1e-6 { reachedTop = frame }
      speed *= 0.95
      frame += 1
      if let reachedTop, frame >= reachedTop + 5 { break }
    }
    #expect(reachedTop != nil, "the fling did not reach the top")
    #expect(store.heldGrowthCount == 1 && store.rows[0].id == first, "the insert was not held until the stop")
    #expect(store.newPostsCount == 4, "the N new count waited with the held insert (it is not held)")
    #expect(sim.topAnchor()?.frame.rowID == first && abs(sim.topAnchor()?.offset ?? .nan) < 1e-6, "\(sim.state())")
    sim.momentum.isDecelerating = false
    sim.step()
    #expect(sim.frameBatches.count == 1 && sim.frameBatches.first?.insertedIDs.count == 4)
    #expect(store.holdLog.releases.last?.reason == .stopped)
    #expect(store.newPostsCount == 4 && store.rows[4].id == first)
    sim.idle(10)
    let anchor = sim.visibleRows().first { $0.rowID == first }
    #expect(anchor.map { abs($0.minY - Double(sim.viewport.minY)) <= 1 } == true, "\(sim.state())")
    #expect(collectionView.contentOffset.y > topOffset, "the inserted rows are not above the anchor")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }
}
