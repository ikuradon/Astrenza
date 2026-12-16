import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Every way the container's restore state changes (a request lands, is replaced or dropped; the hold starts, ends or
/// carries on) has its counterpart in the anchor check, and each is shown both ways: the healthy container passes, and
/// a container that gets that transition wrong, or moves the post after it, is reported. Run in the frame-stepped
/// simulation (seed 1, resolves off): e00100 (150 pt) restored with 85 pt of it above the ruler, so R6 alone would
/// anchor the next row and every case tells the restored row from R6's pick.
@MainActor
@Suite(.serialized)
struct RestoreTransitionTests {
  static let restored = RestoreFixture.restored
  static let savedOffset = RestoreFixture.savedOffset

  // MARK: The hold ends

  enum Motion: String, CaseIterable, CustomTestStringConvertible {
    /// The content offset written directly (as UIKit's own clamp writes it): the delegate sees an uncommanded scroll.
    case uncommanded
    /// The user's scroll, commanded through the frame.
    case commanded
    var testDescription: String { rawValue }
  }

  enum Fault: String, CaseIterable, CustomTestStringConvertible {
    case none
    /// The content moves 50 pt down after the restored row's growth.
    case shifted
    /// The container keeps holding the restored row after the scroll.
    case keepsHold
    var testDescription: String { rawValue }
  }

  /// A scroll of 2/3 pt, commanded or not, ends the hold in the container and in the check; then the restored row grows
  /// by 50 pt and R6's pick (the next row) stays while the restored row moves up. `shifted` moves R6's pick by 50 pt,
  /// and `keepsHold` compensates against the restored row: both must be reported.
  @Test(arguments: Motion.allCases, Fault.allCases)
  func aScrollEndsTheHold(_ motion: Motion, fault: Fault) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    let next = RestoreFixture.row(after: Self.restored, in: sim)
    let scroll: CGFloat = 2.0 / 3
    sim.begin("a scroll ends the hold", moving: true)
    if motion == .uncommanded {
      sim.step { sim.collectionView.contentOffset.y += scroll }
    } else {
      sim.step(scroll: scroll)
    }
    #expect(sim.controller.restoredReference == nil, "the scroll did not end the hold")
    #expect(sim.topAnchor()?.frame.rowID == next, "R6 does not anchor the next row: \(sim.state())")
    if fault == .keepsHold {
      sim.controller.restoredReference = .init(id: Self.restored, offset: RestoreFixture.offset(Self.restored, in: sim))
    }
    let shift = ShiftOnce()
    if fault == .shifted {
      _ = sim.store.addApplyObserver { [weak sim] batch in
        guard let sim, !shift.done, batch.heightChanges.keys.contains(Self.restored) else { return }
        shift.done = true
        sim.collectionView.contentOffset.y -= 50
      }
    }
    let restoredTop = RestoreFixture.offset(Self.restored, in: sim)
    let nextTop = RestoreFixture.offset(next, in: sim)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    #expect(
      abs(RestoreFixture.height(Self.restored, in: sim) - 200) < 1e-6, "the restored row did not grow: \(sim.state())")
    switch fault {
    case .none:
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(abs(RestoreFixture.offset(next, in: sim) - nextTop) < 1e-6, "\(sim.state())")
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - restoredTop + 50) < 1e-6, "\(sim.state())")
    case .shifted:
      #expect(shift.done, "the growth's batch did not apply")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    case .keepsHold:
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - restoredTop) < 1e-6, "\(sim.state())")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    }
  }

  /// An uncommanded scroll ends the hold, and is itself a movement of the post being read: 2 pt is reported.
  @Test func anUncommandedScrollIsJudgedAsAMovement() {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    sim.begin("an uncommanded scroll", moving: false)
    sim.step { sim.collectionView.contentOffset.y += 2 }
    #expect(sim.controller.restoredReference == nil, "the scroll did not end the hold")
    #expect(
      sim.violations.contains { $0.kind == .anchorMoved && $0.detail.contains("off by -2.000") },
      "\(sim.violations.map(\.description))")
  }

  /// One batch expands the restored row (e00112, 60 % of it above the ruler, so R6 anchors e00113) and scrolls the
  /// content 9 pt up: the container compensates the expansion against the restored row, which the hold still keeps
  /// through the batch's measurements, then scrolls and ends the hold. The restored row moves 9 pt up and the next row
  /// by the growth less 9 pt. `faulted`: the content moves up by the growth after the batch, and must be reported.
  @Test(arguments: [false, true])
  func aScrollRequestEndsTheHoldAfterItsBatchsMeasurements(faulted: Bool) throws {
    let row = TimelineRowID("e00112")
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    sim.store.requestRestore(TimelineAnchor(rowID: row, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    let height = RestoreFixture.height(row, in: sim)
    let saved = (-0.6 * height).rounded()
    sim.store.requestRestore(TimelineAnchor(rowID: row, offset: saved), holdsPosition: true)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    let next = RestoreFixture.row(after: row, in: sim)
    #expect(abs(RestoreFixture.offset(row, in: sim) - saved) < 1e-6, "the restore did not land: \(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == next, "R6 does not anchor the next row: \(sim.state())")
    let nextTop = RestoreFixture.offset(next, in: sim)
    let growth = Growth()
    _ = sim.store.addApplyObserver { [weak sim] batch in
      guard let sim, growth.points == nil, batch.heightChanges.keys.contains(row) else { return }
      growth.points = RestoreFixture.height(row, in: sim) - height
      if faulted { sim.collectionView.contentOffset.y += growth.points ?? 0 }
    }
    sim.begin("an expansion with a scroll request", moving: false)
    sim.step {
      sim.store.enqueue(.expand(row), request: 1)
      sim.store.requestScroll(by: 9)
    }
    let batches = sim.frameBatches.filter { $0.heightChanges.keys.contains(row) && !$0.scrollRequests.isEmpty }
    #expect(batches.count == 1, "the expansion and the scroll request did not apply in one batch")
    let points = try #require(growth.points)
    #expect(points > 9, "the row did not grow: \(sim.state())")
    #expect(sim.controller.restoredReference == nil, "the scroll request did not end the hold")
    if faulted {
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    } else {
      #expect(abs(RestoreFixture.offset(row, in: sim) - saved + 9) < 1e-6, "\(sim.state())")
      #expect(abs(RestoreFixture.offset(next, in: sim) - nextTop - points + 9) < 1e-6, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A batch that removes the restored row (its removal waited on screen, shown by the pill's tap) hands its place to
  /// the next row and ends the hold. `shifted`: the content moves 40 pt after the batch, and must be reported.
  @Test(arguments: [false, true])
  func aRemovalOfTheRestoredRowHandsItsPlaceToTheNextRow(shifted: Bool) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    let next = RestoreFixture.row(after: Self.restored, in: sim)
    sim.store.enqueue(.removeLate(Self.restored), request: 1)
    sim.idle(3)
    #expect(sim.store.waitingLateCount == 1, "the removal did not wait")
    let shift = ShiftOnce()
    if shifted {
      _ = sim.store.addApplyObserver { [weak sim] batch in
        guard let sim, !shift.done, batch.removedIDs.contains(Self.restored) else { return }
        shift.done = true
        sim.collectionView.contentOffset.y += 40
      }
    }
    sim.begin("the restored row is removed", moving: false)
    sim.step(userAction: true) { sim.store.showWaitingChanges() }
    #expect(sim.controller.indexByID[Self.restored] == nil, "the removal did not apply")
    #expect(sim.controller.restoredReference == nil, "the removal did not end the hold")
    if shifted {
      #expect(shift.done)
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    } else {
      #expect(abs(RestoreFixture.offset(next, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A jump (a restore that holds nothing) ends an earlier hold, here to the same row and offset; then the restored row
  /// grows and R6's pick stays. `faulted`: the container keeps the earlier hold, and must be reported.
  @Test(arguments: [false, true])
  func aJumpEndsTheHold(faulted: Bool) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    let next = RestoreFixture.row(after: Self.restored, in: sim)
    sim.begin("a jump ends the hold", moving: false)
    sim.step {
      sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: Self.savedOffset), holdsPosition: false)
      sim.controller.applyPendingRestore()
      if faulted { sim.controller.restoredReference = .init(id: Self.restored, offset: Self.savedOffset) }
    }
    #expect(sim.store.pendingRestore == nil, "the jump did not land")
    let nextTop = RestoreFixture.offset(next, in: sim)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    if faulted {
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.controller.restoredReference == nil, "the jump did not end the hold")
      #expect(abs(RestoreFixture.offset(next, in: sim) - nextTop) < 1e-6, "\(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  // MARK: The hold carries on

  enum Rebuild: String, CaseIterable, CustomTestStringConvertible {
    case width, typeSize
    var testDescription: String { rawValue }
  }

  /// A width or type size change is not a user action: the hold carries through it and through the restored row's
  /// later growth, and the restored row stays at its saved offset. `faulted`: the container drops the hold at the
  /// change, and must be reported.
  @Test(arguments: Rebuild.allCases, [false, true])
  func aRebuildKeepsTheHold(_ rebuild: Rebuild, faulted: Bool) throws {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    sim.begin("a rebuild under the hold", moving: false)
    sim.step {
      if faulted { sim.controller.restoredReference = nil }
      switch rebuild {
      case .width:
        sim.window.frame.size.width = 440
        sim.window.layoutIfNeeded()
      case .typeSize:
        sim.controller.update(dynamicTypeSize: .xxxLarge, activation: .none)
      }
    }
    let key = try #require(sim.controller.heightCache?.key)
    #expect(rebuild == .width ? key.width == 440 : key.dynamicTypeSize == .xxxLarge, "the rebuild did not apply")
    sim.idle(5)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    if faulted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(Self.restored.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.controller.restoredReference != nil, "the rebuild ended the hold")
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A phase that pins the restored row starts on the row the landed restore holds; pinning another row is a set-up
  /// that does not match the container, and is reported.
  @Test(arguments: [false, true])
  func aPinnedPhaseStartsOnTheHeldRow(pinsAnotherRow: Bool) {
    let sim = RestoreFixture.restore()
    defer { sim.tearDown() }
    let pinned = pinsAnotherRow ? RestoreFixture.row(after: Self.restored, in: sim) : Self.restored
    sim.begin("a pinned phase", pinning: pinned)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    if pinsAnotherRow {
      #expect(
        sim.violations.contains { $0.kind == .restoreMissed && $0.detail.hasPrefix(pinned.rawValue) },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(abs(RestoreFixture.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
    }
  }
}

/// Whether a test's fault already moved the content.
@MainActor
private final class ShiftOnce {
  var done = false
}

/// How much the expansion grew the row.
@MainActor
private final class Growth {
  var points: CGFloat?
}

/// The restores the restore transition suites start from (seed 1, resolves off).
@MainActor
enum RestoreFixture {
  static let restored = TimelineRowID("e00100")
  static let savedOffset: CGFloat = -85

  /// e00100 restored at the saved offset with a hold, settled; R6 anchors the next row.
  static func restore() -> ContainerSimulation {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    sim.store.requestRestore(TimelineAnchor(rowID: restored, offset: savedOffset), holdsPosition: true)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    #expect(abs(height(restored, in: sim) - 150) < 1e-6, "the restored row is not 150 pt: \(sim.state())")
    #expect(abs(offset(restored, in: sim) - savedOffset) < 1e-6, "the restore did not land: \(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == row(after: restored, in: sim), "R6 anchors the next row: \(sim.state())")
    return sim
  }

  /// e00100 at the ruler after a jump, settled, no hold.
  static func atTheRuler() -> ContainerSimulation {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    sim.store.requestRestore(TimelineAnchor(rowID: restored, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    #expect(abs(offset(restored, in: sim)) < 1e-6, "the jump did not land: \(sim.state())")
    return sim
  }

  static func row(after id: TimelineRowID, in sim: ContainerSimulation) -> TimelineRowID {
    sim.store.rows[(sim.store.index(of: id) ?? 0) + 1].id
  }

  static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return 0 }
    return sim.controller.layout.heights[index]
  }

  /// The row's laid-out top minus the ruler (also for rows off screen).
  static func offset(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return .nan }
    return sim.controller.layout.top(of: index) - sim.controller.rulerY
  }
}
