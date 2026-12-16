import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A restore lands exactly and stays (owner requirement TL-1 b): after a restore the restored row is the
/// compensation reference until the user first touches the list or it scrolls, so a later resolve of the
/// restored row, or of rows above it, does not move it from its saved offset. Run in the frame-stepped
/// simulation (seed 1, resolves off, so only the scripted growth resizes a row), with the review's
/// reproduction: e00100 (150 pt unresolved) restored with 85 pt of it above the ruler, so less than half of it
/// is visible and rule R6 alone would anchor the next row.
@MainActor
@Suite(.serialized)
struct RestoreReferenceTests {
  static let restored = TimelineRowID("e00100")
  static let savedOffset: CGFloat = -85

  /// The restored row resolves (grows by `points`): it stays at its saved offset within 1 pt; the row below it
  /// moves down by the growth.
  @Test(arguments: [50, 200] as [CGFloat])
  func restoredRowThatResolvesStaysAtItsSavedOffset(points: CGFloat) {
    let sim = Self.restore()
    defer { sim.tearDown() }
    let next = Self.row(after: Self.restored, in: sim)
    let nextTop = Self.offset(next, in: sim)
    sim.store.enqueue(.growth(Self.restored, points: points))
    sim.idle(10)
    #expect(
      abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(abs(Self.offset(next, in: sim) - nextTop - points) < 1e-6, "the next row did not move down by the growth")
  }

  /// Rows above the restored row resolve, alone and together with the restored row: it stays at its saved
  /// offset within 1 pt.
  @Test func restoredRowStaysWhenRowsAboveResolve() {
    let sim = Self.restore()
    defer { sim.tearDown() }
    let above = sim.store.rows[(sim.store.index(of: Self.restored) ?? 1) - 1].id
    sim.store.enqueue(.growth(above, points: 120))
    sim.idle(10)
    #expect(
      abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) <= ContainerSimulation.threshold, "\(sim.state())")
    sim.store.enqueue(.growth(above, points: 30))
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    #expect(
      abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) <= ContainerSimulation.threshold, "\(sim.state())")
  }

  /// The restored reference ends at the first touch or scroll; then rule R6 anchors again (here the next row,
  /// since less than half of the restored row is visible), and the restored row's growth moves its top up.
  @Test(arguments: ["touch", "scroll"])
  func firstTouchOrScrollEndsTheRestoredReference(end: String) {
    let sim = Self.restore()
    defer { sim.tearDown() }
    if end == "touch" {
      sim.momentum.isTracking = true
      sim.step()
      sim.momentum.isTracking = false
      sim.step()
    } else {
      sim.step(scroll: 2)
      sim.step(scroll: -2)
    }
    #expect(sim.controller.restoredReference == nil, "\(end) did not end the restored reference")
    let next = Self.row(after: Self.restored, in: sim)
    let nextTop = Self.offset(next, in: sim)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    #expect(abs(Self.offset(next, in: sim) - nextTop) <= ContainerSimulation.threshold, "\(sim.state())")
    #expect(abs(Self.offset(Self.restored, in: sim) - Self.savedOffset + 50) < 1e-6, "\(sim.state())")
  }

  /// The persisted position stays the restored one until the user acts: after a relaunch restore, a batch
  /// arrives (`batch`), the user leaves without touching the list, and the app relaunches again (e00100 still
  /// unresolved). There the restored row resolves (+`points`) and stays at its saved offset within 1 pt.
  @Test(arguments: ["resize above", "resize far below", "top insert", "mute"], [50, 200] as [CGFloat])
  func secondRelaunchAfterABatchStaysAtTheSavedOffset(batch: String, points: CGFloat) throws {
    let first = Self.restore()
    let index = try #require(first.store.index(of: Self.restored))
    switch batch {
    case "resize above": first.store.enqueue(.growth(first.store.rows[index - 1].id, points: 30))
    case "resize far below": first.store.enqueue(.growth(first.store.rows[index + 40].id, points: 30))
    case "top insert": first.store.enqueue(.insertAtTop(count: 2))
    default:
      let author = try #require(first.store.event(first.store.rows[index + 1].id)?.author.id)
      first.store.enqueue(.muteAuthor(authorID: author))
    }
    first.idle(10)
    let persisted = try #require(first.store.readingAnchor)
    first.tearDown()
    #expect(persisted.rowID == Self.restored && abs(persisted.offset - Self.savedOffset) < 1e-6, "\(persisted)")

    let second = ContainerSimulation(seed: 1, restoring: persisted) { $0.resolvesEnabled = false }
    defer { second.tearDown() }
    second.idle(10)
    #expect(abs(Self.offset(Self.restored, in: second) - Self.savedOffset) < 1e-6, "\(second.state())")
    second.store.enqueue(.growth(Self.restored, points: points))
    second.idle(10)
    #expect(
      abs(Self.offset(Self.restored, in: second) - Self.savedOffset) <= ContainerSimulation.threshold,
      "\(batch) +\(points): \(second.state())")
  }

  /// A width-only size change (the window from 402 pt to `width`, as an iPad window resize) is not a user
  /// action: the restored reference holds through it, and the restored row's later growth keeps it at its
  /// saved offset within 1 pt.
  @Test(arguments: [375, 440] as [CGFloat])
  func widthChangeKeepsTheRestoredReference(width: CGFloat) {
    let sim = Self.restore()
    defer { sim.tearDown() }
    #expect(sim.window.frame.width == ContainerSimulation.windowSize.width)
    sim.window.frame.size.width = width
    sim.window.layoutIfNeeded()
    sim.idle(10)
    #expect(sim.controller.restoredReference != nil, "the width change ended the restored reference")
    #expect(
      abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) <= ContainerSimulation.threshold, "\(sim.state())")
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    #expect(
      abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) <= ContainerSimulation.threshold, "\(sim.state())")
  }

  /// A measured phase that begins while the restore holds keeps the restored row: the restored row grows by 50 pt
  /// and stays at its saved offset while the next row, R6's pick, moves down by the growth. `faulted`: the content
  /// moves 50 pt up after the growth's batch (as if the growth were compensated against R6's pick), so the restored
  /// row leaves its saved offset while R6's pick stays, and the check must report the restored row.
  @Test(arguments: [false, true])
  func aPhaseThatBeginsWhileARestoreHoldsKeepsTheRestoredRow(faulted: Bool) throws {
    let sim = Self.restore()
    defer { sim.tearDown() }
    let next = Self.row(after: Self.restored, in: sim)
    let nextTop = Self.offset(next, in: sim)
    let shift = ShiftOnce()
    if faulted {
      _ = sim.store.addApplyObserver { [weak sim] batch in
        guard let sim, !shift.done, batch.heightChanges.keys.contains(Self.restored) else { return }
        shift.done = true
        sim.collectionView.contentOffset.y += 50
      }
    }
    sim.begin("the restored row grows", moving: false)
    sim.store.enqueue(.growth(Self.restored, points: 50))
    sim.idle(10)
    #expect(abs(Self.height(Self.restored, in: sim) - 200) < 1e-6, "the restored row did not grow: \(sim.state())")
    if faulted {
      #expect(shift.done, "the growth's batch did not apply")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(Self.restored.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      #expect(abs(Self.offset(next, in: sim) - nextTop - 50) < 1e-6, "\(sim.state())")
    }
  }

  /// A touch that releases a Dynamic Type change held during a momentum ends the restore's hold first, so the rebuild
  /// keeps R6's pick (the row below the restored one) and the restored row moves by its own growth, without any
  /// scroll in that frame. `faulted`: the container does not see the touch (its momentum source reports none), keeps
  /// the restored row through the rebuild and moves R6's pick, and the check must report it.
  @Test(arguments: [false, true])
  func aTouchThatReleasesAHeldTypeSizeChangeKeepsR6sRow(faulted: Bool) throws {
    let sim = Self.restore()
    defer { sim.tearDown() }
    let controller = sim.controller
    let next = Self.row(after: Self.restored, in: sim)
    sim.begin("a type size change waits for a touch", pinning: Self.restored)
    sim.momentum.isDecelerating = true
    sim.step { controller.update(dynamicTypeSize: .xxxLarge, activation: .none) }
    sim.idle(5)
    #expect(controller.heldRebuild?.dynamicTypeSize == .xxxLarge, "the rebuild was not held")
    #expect(controller.restoredReference != nil, "the restore no longer holds before the touch")
    let restoredTop = Self.offset(Self.restored, in: sim)
    let nextTop = Self.offset(next, in: sim)
    #expect(abs(restoredTop - Self.savedOffset) < 1e-6, "\(sim.state())")
    let blind = ScriptedMomentum()
    if faulted { controller.momentumSource = blind }
    sim.momentum.isTracking = true
    sim.momentum.isDecelerating = false
    sim.step()
    controller.momentumSource = sim.momentum
    sim.momentum.isTracking = false
    #expect(controller.heldRebuild == nil && controller.dynamicTypeSize == .xxxLarge, "the rebuild did not apply")
    #expect(Self.height(Self.restored, in: sim) > 151, "the restored row did not grow: \(sim.state())")
    if faulted {
      #expect(abs(Self.offset(Self.restored, in: sim) - restoredTop) < 1e-6, "\(sim.state())")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(next.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(controller.restoredReference == nil, "the touch did not end the restore's hold")
      #expect(abs(Self.offset(next, in: sim) - nextTop) < 1e-6, "\(sim.state())")
      #expect(Self.offset(Self.restored, in: sim) < restoredTop - 1, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  enum Landing: String, CaseIterable, CustomTestStringConvertible {
    case healthy, omitted, displaced
    var testDescription: String { rawValue }
  }

  /// A restore requested in a measured frame lands in the container's layout pass, with no batch: the restored row is
  /// judged at its requested offset. `omitted`: the request is reported done before the container places its row;
  /// `displaced`: the content moves 40 pt up after the landing. Both must be reported.
  @Test(arguments: Landing.allCases)
  func aRestoreThatLandsInALayoutPassIsJudgedAtItsOffset(_ landing: Landing) throws {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    defer { sim.tearDown() }
    sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    #expect(abs(Self.offset(Self.restored, in: sim)) < 1e-6, "\(sim.state())")
    sim.begin("a restore lands in a layout pass", moving: false)
    sim.step {
      sim.store.requestRestore(TimelineAnchor(rowID: Self.restored, offset: Self.savedOffset), holdsPosition: true)
      if landing == .omitted { sim.store.didRestore() }
      sim.controller.view.setNeedsLayout()
      sim.controller.view.layoutIfNeeded()
      if landing == .displaced { sim.collectionView.contentOffset.y += 40 }
    }
    #expect(sim.frameBatches.isEmpty, "a batch applied in the landing frame")
    switch landing {
    case .healthy:
      #expect(sim.store.pendingRestore == nil, "the restore did not land")
      #expect(abs(Self.offset(Self.restored, in: sim) - Self.savedOffset) < 1e-6, "\(sim.state())")
      sim.idle(5)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    case .omitted:
      #expect(abs(Self.offset(Self.restored, in: sim)) < 1e-6, "the restore landed: \(sim.state())")
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(Self.restored.rawValue) off by 85")
        },
        "\(sim.violations.map(\.description))")
    case .displaced:
      #expect(sim.store.pendingRestore == nil, "the restore did not land")
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(Self.restored.rawValue) off by -40")
        },
        "\(sim.violations.map(\.description))")
    }
  }

  /// A simulation restored to e00100 at the saved offset, settled; e00100 is 150 pt (unresolved).
  private static func restore() -> ContainerSimulation {
    let sim = ContainerSimulation(seed: 1) { $0.resolvesEnabled = false }
    sim.store.requestRestore(TimelineAnchor(rowID: restored, offset: savedOffset), holdsPosition: true)
    sim.controller.applyPendingRestore()
    sim.idle(10)
    #expect(abs(height(restored, in: sim) - 150) < 1e-6, "the restored row is not 150 pt: \(sim.state())")
    #expect(abs(offset(restored, in: sim) - savedOffset) < 1e-6, "the restore did not land: \(sim.state())")
    #expect(sim.topAnchor()?.frame.rowID == row(after: restored, in: sim), "R6 anchors the next row: \(sim.state())")
    return sim
  }

  private static func row(after id: TimelineRowID, in sim: ContainerSimulation) -> TimelineRowID {
    sim.store.rows[(sim.store.index(of: id) ?? 0) + 1].id
  }

  private static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return 0 }
    return sim.controller.layout.heights[index]
  }

  /// The row's laid-out top minus the ruler (also for rows off screen).
  private static func offset(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return .nan }
    return sim.controller.layout.top(of: index) - sim.controller.rulerY
  }
}

/// Whether a test's fault already moved the content.
@MainActor
private final class ShiftOnce {
  var done = false
}
