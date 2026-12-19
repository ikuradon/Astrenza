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
  /// closes, and the band's closing takes the list on over the insert's compensation; the `bandReturnFromOffset` mutant
  /// applies them in the first frame at the top, before UIKit's last frame sets the top again.
  @Test(arguments: [nil, CollectionTimelineMutant.bandClosingNotHeld, .bandReturnFromOffset])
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

  /// A refresh that ends while the list still bounces back after the pull's lift ends the control at the list's top
  /// during that bounce: UIKit runs no animation of its own, the bounce carries the list to its top and ends as a
  /// deceleration. What arrives meanwhile waits for the bounce's end and applies, compensated, in the first frame at
  /// rest. The `closingIgnoresBounceEnd` mutant waits for an animation's end that never comes, until the latch's bound.
  @Test(arguments: [nil, CollectionTimelineMutant.closingIgnoresBounceEnd])
  func aControlEndingDuringTheBounceReleasesTheHoldWhereTheBounceEnds(mutant: CollectionTimelineMutant?) throws {
    let pull = try Self.pulled(mutant: mutant)
    let (sim, control) = (pull.sim, pull.control)
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let gap = try #require(store.gapID)
    let rows = store.rows.count
    let releases = store.holdLog.releases.count
    sim.begin("bounce, the refresh ends during it", moving: true)
    sim.bounceToTop { frame in
      switch frame {
      case 1: store.isRefreshing = false
      case 3: store.enqueue(.insertAtTop(count: 3), request: 1)
      case 4: store.enqueue(.loadGap(gap, count: 5), request: 2)
      default: break
      }
    }
    try #require(!control.isRefreshing && sim.collectionView.refreshControl === control, "not ended at the top")
    try #require(store.rows.count == rows, "applied during the bounce: \(sim.state())")
    sim.begin("at rest", moving: false)
    sim.step()
    let rested = sim.time
    sim.idle(MomentumLatch.closingSettlePolls + 5)
    let released = store.holdLog.releases.dropFirst(releases)
    #expect(store.rows.count == rows + 3 + 5 - 1 && store.gapID == nil, "not everything applied")
    #expect(released.count == 1 && released.first?.items.count == 2, "\(Array(released))")
    #expect(store.rows[3].id == first && store.newPostsCount == 3)
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset) <= ContainerSimulation.threshold, "the first row moved: \(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    if mutant == nil {
      #expect(released.first?.time == rested, "not released in the first frame at rest: \(Array(released))")
    } else {
      #expect(released.first.map { $0.time > rested } ?? false, "the mutant released at the bounce's end")
    }
  }

  /// How UIKit takes the list back to its top after a lift while the band closes.
  enum ReturnAfterLift: CaseIterable, Sendable {
    /// The bounce (a deceleration), as seen in the app.
    case bounce
    /// UIKit's own animation, which sets each frame's offset from where it started and reports its end.
    case animation
  }

  /// A refresh that ends while a finger rests on the list ends the control at the list's top with the list above it:
  /// the return starts at the lift. What arrives meanwhile, the drag included, waits until that return ended, and
  /// then applies, compensated, in one batch: after a bounce in its first frame at rest, after UIKit's own return
  /// once it reported its end (its last three frames at the top already). The `bandReturnFromOffset` mutant releases
  /// in the first frame at the top of UIKit's return, which its last frame undoes.
  @Test(
    arguments: [(.bounce, nil), (.animation, nil), (.animation, .bandReturnFromOffset)]
      as [(ReturnAfterLift, CollectionTimelineMutant?)])
  func aControlEndingUnderAFingerReleasesTheHoldWhereTheReturnAfterTheLiftEnds(
    afterLift: ReturnAfterLift, mutant: CollectionTimelineMutant?
  ) throws {
    let pull = try Self.pulled(mutant: mutant)
    let (sim, control) = (pull.sim, pull.control)
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    let releases = store.holdLog.releases.count
    sim.begin("the refresh ends under the finger", moving: true)
    store.isRefreshing = false
    sim.step()
    try #require(!control.isRefreshing && sim.collectionView.refreshControl === control, "not ended at the top")
    sim.step(before: { store.enqueue(.insertAtTop(count: 3), request: 1) })
    sim.step(scroll: -5)
    try #require(store.rows.count == rows, "applied under the finger: \(sim.state())")
    sim.momentum.isTracking = false
    switch afterLift {
    case .bounce:
      sim.begin("bounce", moving: true)
      sim.bounceToTop()
      sim.begin("at rest", moving: false)
      sim.step()
      let rested = sim.time
      let released = store.holdLog.releases.dropFirst(releases)
      #expect(released.count == 1 && released.first?.time == rested, "\(Array(released))")
    case .animation:
      sim.begin("UIKit's return", moving: true)
      sim.closeRefreshBand(framesAtTop: 3)
      sim.idle(5)
    }
    #expect(store.rows.count == rows + 3 && store.rows[3].id == first, "not applied: \(sim.state())")
    if mutant == nil {
      let offset = try #require(sim.offset(of: first))
      #expect(abs(offset) <= ContainerSimulation.threshold, "the first row moved: \(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.contains { $0.kind == .changedWhileBandCloses }, "\(sim.violations.map(\.description))")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    }
  }

  /// A closing band whose return's end UIKit never reports (the app sent to the background or the list taken out of
  /// its window during the return) does not hold the list for good: once the list has rested at its top for the
  /// latch's bound (`MomentumLatch.closingSettlePolls` frames), what waits applies, compensated.
  @Test func aReturnWithoutItsEndReleasesTheHoldOnceTheListRested() throws {
    let (sim, control) = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    sim.begin("refresh ends at the top", moving: false)
    store.isRefreshing = false
    sim.step()
    try #require(!control.isRefreshing && sim.collectionView.refreshControl === control, "not ended at the top")
    let releases = store.holdLog.releases.count
    sim.begin("band closes, no end reported", moving: true)
    sim.closeRefreshBand(reportsEnd: false) { frame in
      if frame == 3 { store.enqueue(.insertAtTop(count: 3), request: 1) }
    }
    sim.begin("at rest", moving: false)
    var restingFrames = 0
    while store.holdLog.releases.count == releases && restingFrames < 3 * MomentumLatch.closingSettlePolls {
      restingFrames += 1
      sim.step()
    }
    #expect(restingFrames == MomentumLatch.closingSettlePolls, "released after \(restingFrames) frames at rest")
    sim.idle(5)
    #expect(store.rows.count == rows + 3 && store.rows[3].id == first && store.newPostsCount == 3)
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset) <= ContainerSimulation.threshold, "the first row moved: \(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  // MARK: Steps

  /// Seed 1 without resolves, the first row at the ruler (the list at its top); pulled down past the control's
  /// threshold and let go, with a refresh running (`isRefreshing`, standing in for a real fetch), settled with the
  /// control spinning and its band above the first row.
  static func pulledAtTop(
    mutant: CollectionTimelineMutant? = nil
  ) throws -> (sim: ContainerSimulation, control: UIRefreshControl) {
    let pull = try pulled(mutant: mutant)
    let (sim, control) = (pull.sim, pull.control)
    let collectionView = sim.collectionView
    sim.beginSetup("bounce")
    sim.bounceToTop()
    sim.idle(5)
    try #require(control.isRefreshing, "the control is not refreshing")
    let band = collectionView.adjustedContentInset.top - pull.inset
    let spinning = try #require(sim.offset(of: sim.store.rows[0].id))
    try #require(band > 0 && abs(spinning - band) <= ContainerSimulation.threshold, "\(band) \(sim.state())")
    return (sim, control)
  }

  /// Seed 1 without resolves, the first row at the ruler (the list at its top); pulled down past the control's
  /// threshold with a refresh running (`isRefreshing`, standing in for a real fetch), the finger still on the list.
  static func pulled(mutant: CollectionTimelineMutant? = nil) throws -> Pull {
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
    try #require(collectionView.adjustedContentInset.top > inset, "the control added no band")
    try #require(collectionView.contentOffset.y < -collectionView.adjustedContentInset.top, "not pulled past the band")
    return Pull(sim: sim, control: control, inset: inset)
  }

  /// A list pulled past the refresh control's threshold, the finger still on it.
  struct Pull {
    let sim: ContainerSimulation
    let control: UIRefreshControl
    /// The list's top inset without the control's band.
    let inset: CGFloat
  }
}
