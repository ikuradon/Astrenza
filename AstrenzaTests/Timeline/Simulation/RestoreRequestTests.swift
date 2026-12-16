import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A restore request lands by every path the container lands it and is judged at its requested offset; a request
/// replaced or dropped before it lands is no landing. Each case is shown both ways: the healthy container passes, and
/// a move of the post after the landing (or instead of it) is reported. The frame-stepped simulation, seed 1, resolves
/// off, as `RestoreTransitionTests`.
@MainActor
@Suite(.serialized)
struct RestoreRequestTests {
  static let restored = RestoreFixture.restored
  static let savedOffset = RestoreFixture.savedOffset

  enum Path: String, CaseIterable, CustomTestStringConvertible {
    /// The test calls the container's landing (as the request's observation and the tests' set-up do).
    case directCall
    /// A batch lands it: a jump lands with the next batch.
    case batch
    var testDescription: String { rawValue }
  }

  /// A restore requested in a measured frame lands by `path` and is judged at its requested offset. `displaced`: the
  /// content moves 40 pt up right after the landing, and must be reported.
  @Test(arguments: Path.allCases, [false, true])
  func aRestoreLandsAtItsOffset(_ path: Path, displaced: Bool) throws {
    let sim = RestoreFixture.atTheRuler()
    defer { sim.tearDown() }
    let landed = LandedInBatch()
    _ = sim.store.addApplyObserver { [weak sim] batch in
      guard let sim, path == .batch, !landed.done, sim.store.pendingRestore == nil, !batch.heightChanges.isEmpty
      else { return }
      landed.done = true
      if displaced { sim.collectionView.contentOffset.y += 40 }
    }
    sim.begin("a restore lands", moving: false)
    sim.step {
      switch path {
      case .directCall:
        sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: Self.savedOffset), holdsPosition: true)
        sim.controller.applyPendingRestore()
        if displaced { sim.collectionView.contentOffset.y += 40 }
      case .batch:
        sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: Self.savedOffset), holdsPosition: false)
        sim.store.enqueue(.growth(TimelineRowID("e00150"), points: 5))
      }
    }
    #expect(sim.store.pendingRestore == nil, "the restore did not land")
    if path == .batch { #expect(landed.done, "the batch did not land the restore") }
    if displaced {
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(Self.restored.rawValue) off by -40")
        },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A restore requested between frames lands when the container's observation of the request runs (before the next
  /// frame), and is judged at its requested offset. `displaced`: the content moves 40 pt up after the landing.
  @Test(arguments: [false, true])
  func aRestoreLandedByItsObservationIsJudgedAtItsOffset(displaced: Bool) async throws {
    let sim = RestoreFixture.atTheRuler()
    defer { sim.tearDown() }
    sim.begin("a restore lands by its observation", moving: false)
    sim.step()
    sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: Self.savedOffset), holdsPosition: true)
    for _ in 0..<100 where sim.store.pendingRestore != nil { await Task.yield() }
    #expect(sim.store.pendingRestore == nil, "the observation did not land the restore")
    #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
    if displaced { sim.collectionView.contentOffset.y += 40 }
    sim.step()
    if displaced {
      // The move also ends the hold, so the frame keeps R6's pick, moved by the same 40 pt.
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.contains("off by -40.000") },
        "\(sim.violations.map(\.description))")
    } else {
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  enum Replacement: String, CaseIterable, CustomTestStringConvertible {
    /// By a request for a row the list does not have: nothing lands.
    case rowNotInTheList
    /// By a request for another row the list has: that one lands, in the frame's layout pass.
    case rowInTheList
    var testDescription: String { rawValue }
  }

  /// A request (e00100 from -85 to -125 pt) replaced before it lands is not a landing. `shifted`: the content moves
  /// 40 pt up in that frame (after the replacing request lands, when it can), and must be reported.
  @Test(arguments: Replacement.allCases, [false, true])
  func aReplacedRequestIsNotALanding(_ replacement: Replacement, shifted: Bool) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    let next = RestoreFixture.row(after: Self.restored, in: sim)
    let nextTop = RestoreFixture.offset(next, in: sim)
    sim.begin("a request replaced before it lands", moving: false)
    sim.step {
      sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: -125), holdsPosition: true)
      switch replacement {
      case .rowNotInTheList:
        sim.store.requestRestore(TimelineAnchor(rowID: TimelineRowID("x-absent"), offset: 0), holdsPosition: true)
      case .rowInTheList:
        sim.store.requestRestore(TimelineAnchor(rowID: next, offset: nextTop), holdsPosition: true)
        sim.controller.view.setNeedsLayout()
        sim.controller.view.layoutIfNeeded()
        #expect(sim.store.pendingRestore == nil, "the replacing request did not land")
      }
      if shifted { sim.collectionView.contentOffset.y += 40 }
    }
    #expect(sim.frameBatches.isEmpty, "a batch applied")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.contains("off by -40") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A request for a row the list does not have, reported done (a source drops a restore whose post is gone), is not a
  /// landing: the hold on e00100 carries on. `shifted`: the content moves 40 pt up, and must be reported.
  @Test(arguments: [false, true])
  func aDroppedRequestIsNotALanding(shifted: Bool) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    sim.begin("a request dropped", moving: false)
    sim.step {
      sim.store.requestRestore(TimelineAnchor(rowID: TimelineRowID("x-absent"), offset: 0), holdsPosition: true)
      sim.store.didRestore()
      if shifted { sim.collectionView.contentOffset.y += 40 }
    }
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.contains("off by -40") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.controller.restoredReference != nil, "the dropped request ended the hold")
      sim.store.enqueue(.growth(Self.restored, points: 50))
      sim.idle(10)
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// The home source drops a relaunch restore whose post a deletion removed (`retargetGoneRestore`, no other post left)
  /// before the list sees the removal: the request ends while its row is still in the list, and no landing happened.
  /// The removal keeps the post's place for the row taking it (the window-end gap row), not the requested offset.
  /// `shifted`: the content moves 40 pt up after the removal applies, and must be reported.
  @Test(arguments: [false, true])
  func aRestoreTheSourceDropsWithItsPostIsNotALanding(shifted: Bool) throws {
    let alice = HomeFixtures.key(1)
    let post = HomeFixtures.event(alice, 1_000)
    let row = HomeTimelineSource.rowID(post.id)
    let order = HomeOrder(createdAt: post.createdAt, id: post.id)
    let source = HomeTimelineSource(authors: [alice])
    source.start([post], cut: true)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = try #require(source.rowIDs.last)
    #expect(source.rowIDs == [row, gap], "\(source.rowIDs.map(\.rawValue))")
    let top = try #require(sim.offset(of: row))
    let moved = LandedInBatch()
    _ = source.addApplyObserver { [weak sim] batch in
      guard let sim, shifted, batch.removedIDs.contains(row) else { return }
      moved.done = true
      sim.collectionView.contentOffset.y += 40
    }
    var pendingBeforeTheTick = false
    var rowInTheListBeforeTheTick = false
    sim.begin("a restore dropped with its post", moving: false)
    sim.step(userAction: true) {
      source.restore(
        HomeRestore(saved: HomeSavedPosition(post: post.id, offset: Double(top - 40), marker: order), order: order))
      source.receive([HomeFixtures.deletion(alice, 1_100, of: [post.id])])
      // Shown at once, as the pill's tap shows what waits.
      source.showWaitingChanges()
    } afterScroll: {
      pendingBeforeTheTick = source.pendingRestore?.rowID == row
      rowInTheListBeforeTheTick = sim.controller.indexByID[row] != nil
    }
    #expect(pendingBeforeTheTick, "the restore was not pending before the tick")
    #expect(rowInTheListBeforeTheTick, "the post's row was not in the list before the tick")
    #expect(sim.frameBatches.contains { $0.removedIDs.contains(row) }, "the deletion's batch did not run")
    #expect(source.pendingRestore == nil, "the source did not drop the restore")
    #expect(source.index(of: row) == nil && sim.controller.indexByID[row] == nil, "the post is still shown")
    if shifted {
      #expect(moved.done, "the shift did not run")
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(gap.rawValue) off by -40")
        },
        "\(sim.violations.map(\.description))")
    } else {
      let gapTop = try #require(sim.offset(of: gap))
      #expect(abs(gapTop - top) < 1e-6, "the gap row is at \(gapTop), the post was at \(top)")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }
}

/// Whether a batch landed the restore.
@MainActor
private final class LandedInBatch {
  var done = false
}
