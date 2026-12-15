import Foundation
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// In a moving frame the check judges the row the container compensates the frame's batches against: R6's pick of the
/// layout they meet, after the scroll. That row must sit where it was before the scroll, moved by the scroll alone, and
/// the batch rules apply to it, not to a pinned row the scroll took past the ruler.
@MainActor
@Suite(.serialized)
struct RowTakingOverTests {
  enum ScrollStepFault: String, CaseIterable, CustomTestStringConvertible {
    /// 600 pt, no batch: the scroll takes the pin out of view.
    case jump
    /// 600 pt, with a batch growing a row below the one the list anchors to after the scroll.
    case jumpWithGrowthBelow
    /// 105 pt, while a batch grows the pinned row: it stays on screen, less than half of it below the ruler.
    case jumpWhileThePinGrows
    var testDescription: String { rawValue }
    var points: CGFloat { self == .jumpWhileThePinGrows ? 105 : 600 }
  }

  /// A row that takes the pin over in a frame (R6's pick after the scroll, whether the scroll took the pin out of view
  /// or past the ruler while a batch grows it) is judged against where it was before the frame's scroll, not where the
  /// scroll step left it (seed 1, no resolves, workload checks, e00100 pinned at the ruler). Scrolling the fault's
  /// distance in one drag frame hands the pin over and passes; scrolling 1 pt while the container's scroll handling
  /// moves the content the rest of the way puts the same rows in the same places, and fails the check on the row taking
  /// over.
  @Test(arguments: ScrollStepFault.allCases, [false, true])
  func aRowTakingThePinOverIsJudgedAgainstItsPlaceBeforeTheScroll(_ fault: ScrollStepFault, faulted: Bool) throws {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    sim.checkAsAWorkload()
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    var grown: TimelineRowID?
    switch fault {
    case .jump: break
    case .jumpWithGrowthBelow:
      let below = try #require(sim.controller.ids[index...].first { (sim.offset(of: $0) ?? 0) > fault.points + 100 })
      grown = below
    case .jumpWhileThePinGrows: grown = pinned
    }
    sim.begin("a row takes the pin over", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let handoffs = sim.handoffs
    let unjudged = sim.unjudgedFrames
    let scroll = faulted ? 1 : fault.points + 1
    sim.step(
      scroll: scroll, before: { if let grown { store.enqueue(.growth(grown, points: 20)) } },
      afterScroll: { if faulted { sim.collectionView.contentOffset.y += fault.points } })
    if let grown { #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(grown) }, "\(sim.state())") }
    #expect(sim.unjudgedFrames == unjudged, "the frame went unjudged: \(sim.state())")
    let judged = try #require(sim.judgedRow)
    let judgedIndex = try #require(sim.controller.indexByID[judged])
    #expect(judgedIndex > index, "\(sim.state())")
    if let grown, grown != pinned {
      #expect(try #require(sim.controller.indexByID[grown]) > judgedIndex, "\(sim.state())")
    }
    #expect(sim.handoffs == handoffs + 1, "\(sim.state())")
    if fault == .jumpWhileThePinGrows {
      #expect(sim.visibleRows().contains { $0.rowID == pinned }, "the pin left the screen: \(sim.state())")
    }
    if faulted {
      #expect(
        sim.violations.contains {
          $0.kind == .anchorMoved && $0.detail.hasPrefix("\(judged.rawValue) off by -\(Int(fault.points)).")
        }, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A removal that applies in a drag frame whose scroll took R6 past the removed row, while a quarter of it still
  /// shows, moves no row (seed 1, no resolves, workload checks): e00100 at the ruler, its removal waiting under R11,
  /// one drag frame scrolls three quarters through it and shows what waits. The container compensates against the row
  /// R6 names in the layout the batch meets, the next one, which keeps its place; that row is not the removed row's
  /// replacement. A shift of the content after the batch that puts the next row at the removed row's top fails the
  /// check on it.
  @Test(arguments: [false, true])
  func aRemovalOfThePinAfterR6PassedItMovesNoRow(shifted: Bool) throws {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    sim.checkAsAWorkload()
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    let next = sim.controller.ids[index + 1]
    let height = sim.controller.layout.heights[index]
    sim.begin("the removal waits on screen", moving: false)
    store.enqueue(.removeLate(pinned), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 1, "the removal did not wait")
    if shifted {
      _ = store.addApplyObserver { [weak sim] batch in
        guard let sim, batch.removedIDs.contains(pinned) else { return }
        sim.collectionView.contentOffset.y += height
      }
    }
    sim.momentum.isTracking = true
    sim.begin("show the removal three quarters through it", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let scroll = (0.75 * height).rounded()
    var anchorBeforeTheBatch: TimelineRowID?
    var shown = false
    sim.step(
      scroll: scroll, userAction: true, before: { store.showWaitingChanges() },
      afterScroll: {
        anchorBeforeTheBatch = sim.topAnchor()?.frame.rowID
        shown = sim.visibleRows().contains { $0.rowID == pinned }
      })
    #expect(anchorBeforeTheBatch == next, "R6 did not pass the removed row before the batch: \(sim.state())")
    #expect(shown, "the removed row was not on screen when the batch met the layout")
    #expect(sim.frameBatches.contains { $0.removedIDs.contains(pinned) }, "\(sim.state())")
    #expect(sim.judgedRow == next, "\(sim.state())")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(next.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: next).map { abs($0 - (height - scroll)) < 1e-6 } == true, "\(sim.state())")
    }
  }
}
