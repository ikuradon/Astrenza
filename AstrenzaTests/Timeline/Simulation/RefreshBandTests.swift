import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The band of a pull at the list's top, on the synthetic source (seed 1, resolves off, so only the scripted
/// changes move rows; decision 0002 "Home on the account's sync" and "Hold"). The refresh ends only once what it
/// brought has applied; one that ends at the list's top takes the list back to it by UIKit's animation, which sets
/// each frame's offset from where it started (`ContainerSimulation.closeRefreshBand`), and until the list rests there
/// the hold keeps every top insert, gap load and height change, which then apply, compensated, in one batch.
@MainActor
@Suite(.serialized)
struct RefreshBandTests {
  /// What arrives while a finger pulls the list waits until it was lifted and the list stands still, whether it
  /// refreshes or not: applied at once, a post above would close the space under the finger, and the pull would be lost.
  @Test(arguments: [50, 90])
  func whatArrivesDuringAPullWaitsUntilTheListStandsStill(distance: Int) throws {
    let sim = try Self.atTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    let refreshes = distance == 90
    store.isRefreshing = refreshes
    sim.begin("pull", moving: true)
    sim.momentum.isTracking = true
    for step in 0..<distance / 10 {
      sim.step(scroll: -10, before: { if step == 2 { store.enqueue(.insertAtTop(count: 3), request: 1) } })
    }
    #expect(store.rows.count == rows, "applied under the finger: \(sim.state())")
    sim.controller.pull?.lifted()
    #expect(sim.controller.pull?.isRunning == refreshes && (sim.band > 0) == refreshes)
    sim.bounceToTop()
    #expect(store.rows.count == rows, "applied during the bounce: \(sim.state())")
    sim.idle(5)
    #expect(store.rows.count == rows + 3 && store.rows[3].id == first)
    let offset = try #require(sim.offset(of: first))
    #expect(abs(offset - (refreshes ? ListPull.band : 0)) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A top insert queued when the refresh ends lands while the band is open (`TimelineStore.hasUnappliedChanges`):
  /// its compensation takes the list away from its top, and the refresh then ends there and moves nothing. Ended first,
  /// at the list's top, it would leave the band to close.
  @Test func aTopInsertQueuedWhenTheRefreshEndsLandsBeforeTheBandGoes() throws {
    let sim = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let spinning = try #require(sim.offset(of: first))
    sim.begin("refresh ends with a top insert queued", moving: false)
    store.enqueue(.insertAtTop(count: 3), request: 1)
    store.isRefreshing = false
    sim.step()
    sim.idle(5)
    #expect(sim.band == 0, "the refresh did not end")
    #expect(!sim.controller.isAboveContentTop, "it ended at the list's top")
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
    let sim = try Self.pulledAtTop(mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let grown = store.rows[1].id
    let gap = try #require(store.gapID)
    let rows = store.rows.count
    sim.begin("refresh ends at the top", moving: false)
    store.isRefreshing = false
    sim.step()
    try #require(sim.band == 0, "the refresh did not end")
    try #require(sim.controller.isAboveContentTop, "it ended away from the list's top")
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

  /// A refresh can end while the list still bounces back after the pull's lift: no animation runs then, the bounce carries the list to its top and ends as a
  /// deceleration. What arrives meanwhile waits for the bounce's end and applies, compensated, in the first frame at
  /// rest. The `closingIgnoresBounceEnd` mutant waits for an animation's end that never comes, until the latch's bound.
  @Test(arguments: [nil, CollectionTimelineMutant.closingIgnoresBounceEnd])
  func aRefreshEndingDuringTheBounceReleasesTheHoldWhereTheBounceEnds(mutant: CollectionTimelineMutant?) throws {
    let sim = try Self.pulled(mutant: mutant)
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
    try #require(sim.band == 0, "the refresh did not end")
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

  /// How the list goes back to its top after a lift while the band closes.
  enum ReturnAfterLift: CaseIterable, Sendable {
    /// The bounce (a deceleration), as seen in the app.
    case bounce
    /// UIKit's own animation, which sets each frame's offset from where it started and reports its end.
    case animation
  }

  /// A refresh can end while a finger that took the list again rests on it: the return starts at the lift. What arrives meanwhile, the drag included, waits until that return ended, and
  /// then applies, compensated, in one batch: after a bounce in its first frame at rest, after UIKit's own return
  /// once it reported its end (its last three frames at the top already). The `bandReturnFromOffset` mutant releases
  /// in the first frame at the top of UIKit's return, which its last frame undoes.
  @Test(
    arguments: [(.bounce, nil), (.animation, nil), (.animation, .bandReturnFromOffset)]
      as [(ReturnAfterLift, CollectionTimelineMutant?)])
  func aRefreshEndingUnderAFingerReleasesTheHoldWhereTheReturnAfterTheLiftEnds(
    afterLift: ReturnAfterLift, mutant: CollectionTimelineMutant?
  ) throws {
    let sim = try Self.pulled(mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    let releases = store.holdLog.releases.count
    (sim.momentum.isTracking, sim.momentum.isDecelerating) = (true, false)
    sim.begin("the refresh ends under the finger", moving: true)
    store.isRefreshing = false
    sim.step()
    try #require(sim.band == 0 && sim.controller.isAboveContentTop, "not ended at the top")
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
    let sim = try Self.pulledAtTop()
    defer { sim.tearDown() }
    let store = sim.store
    let first = store.rows[0].id
    let rows = store.rows.count
    sim.begin("refresh ends at the top", moving: false)
    store.isRefreshing = false
    sim.step()
    try #require(sim.band == 0 && sim.controller.isAboveContentTop, "not ended at the top")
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

  /// A list pulled at its top, with a refresh running (`isRefreshing`, standing in for a real fetch), settled with its
  /// band above the first row.
  static func pulledAtTop(mutant: CollectionTimelineMutant? = nil) throws -> ContainerSimulation {
    let sim = try pulled(mutant: mutant)
    sim.beginSetup("bounce")
    sim.bounceToTop()
    sim.idle(5)
    try #require(sim.controller.pull?.isRunning == true, "the refresh does not run")
    let offset = try #require(sim.offset(of: sim.store.rows[0].id))
    try #require(abs(offset - ListPull.band) <= ContainerSimulation.threshold, "\(sim.state())")
    return sim
  }

  /// The same right after the lift, the list yet to bounce back.
  static func pulled(mutant: CollectionTimelineMutant? = nil) throws -> ContainerSimulation {
    let sim = try atTop(mutant: mutant)
    sim.beginSetup("pull")
    sim.store.isRefreshing = true
    sim.pull()
    let collectionView = sim.collectionView
    try #require(sim.band == ListPull.band, "no band")
    try #require(collectionView.contentOffset.y < -collectionView.adjustedContentInset.top, "not pulled past the band")
    return sim
  }

  /// Seed 1 without resolves, the first row at the ruler: the list at its top.
  static func atTop(mutant: CollectionTimelineMutant? = nil) throws -> ContainerSimulation {
    let sim = ContainerSimulation(seed: 1, mutant: mutant) { $0.resolvesEnabled = false }
    sim.beginSetup("place the first row")
    sim.store.requestRestore(TimelineAnchor(rowID: sim.store.rows[0].id, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    let collectionView = sim.collectionView
    let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
    try #require(abs(top) <= 1e-6, "the list is not at its top: \(sim.state())")
    return sim
  }
}
