import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The refresh control's band at the list's top, on the synthetic source (seed 1, resolves off, so only the scripted
/// changes move rows; decision 0002 "Home on the account's sync" and "Hold"). The control ends only once what the
/// refresh brought has applied; one that ends at the list's top makes UIKit animate the list back to its top, setting
/// each frame's offset from where it started (`ContainerSimulation.closeRefreshBand`), and until the list rests there
/// the hold keeps every top insert, gap load and height change, which then apply, compensated, in one batch.
@MainActor
@Suite(.serialized)
struct RefreshBandTests {
  /// A top insert queued when the refresh ends lands while the control is open (`TimelineStore.hasUnappliedChanges`):
  /// its compensation takes the list away from its top, and the control then ends there, replaced. Ended first, at the
  /// list's top, it would leave the control in place and the band to close.
  @Test func aTopInsertQueuedWhenTheRefreshEndsLandsBeforeTheControlEnds() throws {
    let (sim, control) = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let spinning = try #require(sim.offset(of: first))
    sim.begin("refresh ends with a top insert queued", moving: false)
    store.enqueue(.insertAtTop(count: 3), request: 1)
    store.isRefreshing = false
    sim.step()
    sim.idle(5)
    #expect(!control.isRefreshing, "the control kept spinning")
    #expect(sim.collectionView.refreshControl !== control, "the control ended at the list's top")
    #expect(store.rows[3].id == first && store.newPostsCount == 3)
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset - spinning) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A refresh that brought nothing ends at the list's top. A top insert, a gap load and a row's growth that arrive
  /// while the band closes wait until its return ended, then apply in one batch, compensated: the first row
  /// rests at the ruler with the inserted rows above it. The `bandClosingNotHeld` mutant applies them while the band
  /// closes, and the band's closing takes the list on over the insert's compensation.
  @Test(arguments: [nil, CollectionTimelineMutant.bandClosingNotHeld])
  func whatArrivesWhileTheBandClosesWaitsUntilTheListRestsAtItsTop(mutant: CollectionTimelineMutant?) throws {
    let (sim, control) = try Self.pulledAtTop(mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let grown = store.rows[1].id
    let gap = try #require(store.gapID)
    let rows = store.rows.count
    sim.begin("refresh ends at the top", moving: false)
    store.isRefreshing = false
    sim.step()
    try #require(!control.isRefreshing, "the control kept spinning")
    try #require(sim.collectionView.refreshControl === control, "the control ended away from the list's top")
    let releases = store.holdLog.releases.count
    sim.begin("band closes", moving: true)
    // The last three frames at the top: the hold waits for the end UIKit reports, not for the offset.
    sim.closeRefreshBand(framesAtTop: 3) { frame in
      switch frame {
      case 3: store.enqueue(.insertAtTop(count: 3), request: 1)
      case 5: store.enqueue(.loadGap(gap, count: 5), request: 2)
      case 7: store.enqueue(.growth(grown, points: 40), request: 3)
      default: break
      }
    }
    sim.idle(5)
    #expect(store.rows.count == rows + 3 + 5 - 1 && store.gapID == nil, "not everything applied")
    if mutant == nil {
      let released = store.holdLog.releases.dropFirst(releases)
      #expect(released.count == 1 && released.first?.reason == .stopped, "\(Array(released))")
      #expect(released.first?.items.count == 3, "\(Array(released))")
      #expect(store.rows[3].id == first && store.newPostsCount == 3)
      let offset = try #require(sim.offset(of: first))
      #expect(abs(offset) <= ContainerSimulation.threshold, "the first row moved: \(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.contains { $0.kind == .changedWhileBandCloses }, "\(sim.violations.map(\.description))")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    }
  }

  // MARK: Steps

  /// Seed 1 without resolves, the first row at the ruler (the list at its top); pulled down past the control's
  /// threshold and let go, with a refresh running (`isRefreshing`, standing in for a real fetch), settled with the
  /// control spinning and its band above the first row.
  static func pulledAtTop(
    mutant: CollectionTimelineMutant? = nil
  ) throws -> (sim: ContainerSimulation, control: UIRefreshControl) {
    let sim = ContainerSimulation(seed: 1, mutant: mutant) { $0.resolvesEnabled = false }
    let store = sim.store
    let first = store.rows[0].id
    sim.beginSetup("place the first row")
    store.requestRestore(TimelineAnchor(rowID: first, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    let collectionView = sim.collectionView
    let inset = collectionView.adjustedContentInset.top
    try #require(abs(collectionView.contentOffset.y + inset) <= 1e-6, "the list is not at its top: \(sim.state())")
    let control = try #require(collectionView.refreshControl, "no refresh control")
    sim.beginSetup("pull")
    sim.momentum.isTracking = true
    for _ in 0..<9 { sim.step(scroll: -10) }
    store.isRefreshing = true
    control.beginRefreshing()
    sim.controller.refreshControlDidTrigger()
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    let rest = -collectionView.adjustedContentInset.top
    for _ in 0..<20 where collectionView.contentOffset.y < rest {
      sim.step(scroll: min(10, rest - collectionView.contentOffset.y))
    }
    sim.momentum.isDecelerating = false
    sim.idle(5)
    try #require(control.isRefreshing, "the control is not refreshing")
    let band = collectionView.adjustedContentInset.top - inset
    let spinning = try #require(sim.offset(of: first))
    try #require(band > 0 && abs(spinning - band) <= ContainerSimulation.threshold, "\(band) \(sim.state())")
    return (sim, control)
  }
}
