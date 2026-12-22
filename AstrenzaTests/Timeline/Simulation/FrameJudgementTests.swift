import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The anchor check judges a frame once, as a whole: the row the container keeps at the end of the frame must be where
/// the frame's reference was before it, moved by the commanded scroll and placed by the container's rules, within
/// 1 pt. A movement split between the steps of a frame adds up, a move before the frame's scroll counts, and a row the
/// container measures on the way keeps its place without looking like a jump.
@MainActor
@Suite(.serialized)
struct FrameJudgementTests {
  typealias Fix = HomeFixtures

  /// A frame that moves the content 2/3 pt as its scroll is handled and 2/3 pt more after its batch fails (seed 1, no
  /// resolves, workload checks): e00100 at the ruler, the removal of the row three below it waiting under R11, one drag
  /// frame scrolls three quarters through e00100 and shows the removal, so R6 names the next row before the batch.
  /// Each step alone stays within 1 pt; the frame moves the next row by 4/3 pt. Scrolling the same distance without
  /// the two moves passes.
  @Test(arguments: [false, true])
  func aDriftSplitBetweenTheScrollAndTheBatchIsJudgedWhole(faulted: Bool) throws {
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
    let removed = sim.controller.ids[index + 3]
    let height = sim.controller.layout.heights[index]
    sim.begin("the removal below waits on screen", moving: false)
    store.enqueue(.removeLate(removed), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 1, "the removal did not wait")
    let drift: CGFloat = 2.0 / 3
    if faulted {
      _ = store.addApplyObserver { [weak sim] batch in
        guard let sim, batch.removedIDs.contains(removed) else { return }
        sim.collectionView.contentOffset.y += drift
      }
    }
    sim.momentum.isTracking = true
    sim.begin("drag past the pin as the removal below applies", moving: true)
    let scroll = (0.75 * height).rounded()
    let before = try #require(sim.offset(of: next))
    var anchorBeforeTheBatch: TimelineRowID?
    sim.step(
      scroll: scroll, userAction: true, before: { store.showWaitingChanges() },
      afterScroll: {
        if faulted { sim.collectionView.contentOffset.y += drift }
        anchorBeforeTheBatch = sim.topAnchor()?.frame.rowID
      })
    #expect(anchorBeforeTheBatch == next, "R6 did not pass e00100 before the batch: \(sim.state())")
    #expect(sim.frameBatches.contains { $0.removedIDs.contains(removed) }, "\(sim.state())")
    if faulted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(next.rawValue) off by -1.333") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: next).map { abs($0 - (before - scroll)) < 1e-6 } == true, "\(sim.state())")
    }
  }

  /// A move of the content before the frame's scroll that changes R6's pick fails (seed 1, no resolves, workload
  /// checks, e00100 at the ruler): 100 pt in the frame's first work, then a 1 pt drag, leaves less than half of e00100
  /// on screen. Dragging the whole 101 pt puts every row in the same place and passes.
  @Test(arguments: [false, true])
  func aMoveBeforeTheScrollThatChangesR6sPickIsJudged(faulted: Bool) throws {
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
    let jump: CGFloat = 100
    #expect(sim.controller.layout.heights[index] / 2 < jump + 1, "e00100 is too tall for the jump to pass half of it")
    sim.momentum.isTracking = true
    sim.begin("a move before the scroll", moving: true)
    sim.step(scroll: faulted ? 1 : jump + 1) {
      if faulted { sim.collectionView.contentOffset.y += jump }
    }
    #expect(sim.topAnchor()?.frame.rowID == next, "R6 did not pass e00100: \(sim.state())")
    #expect(sim.offset(of: pinned).map { abs($0 + jump + 1) < 1e-6 } == true, "\(sim.state())")
    if faulted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.contains("off by -100.000") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    }
  }

  /// A Dynamic Type change during a drag keeps the post being read (seed 1, no resolves, e00100 at the ruler): the
  /// container re-measures every row near it and keeps it in place. The `uncompensated` mutant, which leaves the content
  /// where it was, moves it and fails. (No workload checks: a type size change is no batch's declared height change.)
  @Test(arguments: [nil, CollectionTimelineMutant.uncompensated])
  func aTypeSizeChangeDuringADragKeepsThePost(mutant: CollectionTimelineMutant?) throws {
    let sim = ContainerSimulation(seed: 1, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    let height = sim.controller.layout.heights[index]
    sim.momentum.isTracking = true
    sim.begin("type size during a drag", moving: true)
    sim.step(scroll: 2) { sim.controller.update(dynamicTypeSize: .xxxLarge, activation: .none) }
    let after = try #require(sim.controller.indexByID[pinned].map { sim.controller.layout.heights[$0] })
    #expect(after > height, "the type size did not grow e00100: \(height) -> \(after)")
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: pinned).map { abs($0 + 2) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
    }
  }

  /// A row the scroll measures on the way keeps its place, and a deletion in the same frame is judged from the layout
  /// that measurement left (a home list of 35 newer and 25 older posts around a gap row, the post above the gap only
  /// estimated). One drag frame scrolls from the top until the estimated gap row sits 15 pt short of half the estimate
  /// below the ruler: R6 names the gap row in the layout the scroll meets, the container keeps it there as it measures
  /// the post above, which is shorter than the estimate, so that post becomes R6's pick; the same frame deletes that
  /// post, and the gap row takes its place. No row jumped; a 40 pt shift of the content after the batch fails.
  @Test(arguments: [false, true])
  func aRowMeasuredDuringADragThenDeletedMovesNoRow(shifted: Bool) throws {
    let (source, newer) = Self.listAroundAGap()
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.checkAsAWorkload()
    let gap = HomeGap.rowID(lowerBound: 2_001)
    let index = try #require(source.index(of: gap))
    let above = source.rowIDs[index - 1]
    let abovePost = try #require(newer.last)
    #expect(HomeTimelineSource.rowID(abovePost.id) == above, "the post above the gap is not the oldest newer post")
    let cache = try #require(sim.controller.heightCache)
    #expect(!cache.isMeasured(above), "the post above the gap is measured before the scroll")
    if shifted {
      _ = source.addApplyObserver { [weak sim] batch in
        guard let sim, batch.removedIDs.contains(above) else { return }
        // Down the screen: up, the shift would take the gap row past half of itself and R6 to the post below it.
        sim.collectionView.contentOffset.y -= 40
      }
    }
    sim.momentum.isTracking = true
    sim.begin("drag to the gap as the post above it is deleted", moving: true)
    let gapTop = cache.estimate / 2 - 15
    let scroll = try #require(sim.offset(of: gap)) - gapTop
    var measured: CGFloat?
    var anchorAfterTheScroll: TimelineRowID?
    sim.step(
      scroll: scroll, userAction: true,
      before: {
        source.receive([Fix.deletion(Fix.key(1), 3_100, of: [abovePost.id])])
        source.showWaitingChanges()
      },
      afterScroll: {
        measured = cache.isMeasured(above) ? cache.height(above) : nil
        anchorAfterTheScroll = Self.anchor(in: sim)
      })
    let height = try #require(measured, "the scroll did not measure the post above the gap")
    #expect(height / 2 < gapTop, "the measured post above the gap shows less than half: \(height)")
    #expect(anchorAfterTheScroll == above, "R6 did not name the post above the gap: \(sim.state())")
    #expect(sim.frameBatches.contains { $0.removedIDs.contains(above) }, "\(sim.state())")
    if shifted {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(gap.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: gap).map { abs($0 - (gapTop - height)) < 1e-6 } == true, "\(sim.state())")
    }
  }

  /// A home list of 35 newer and 25 older posts by one author around a gap row, and the newer posts.
  private static func listAroundAGap() -> (HomeTimelineSource, [Event]) {
    let alice = Fix.key(1)
    let source = HomeTimelineSource(authors: [alice])
    source.showGaps([2_001...2_650])
    let newer = (0..<35).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
    let older = (0..<25).map { Fix.event(alice, 2_000 - 10 * Int64($0)) }
    source.start(newer + older, cut: false)
    source.tick(now: 1)
    return (source, newer)
  }

  /// R6's pick of the layout as it is now, before the frame lays out cells for it.
  private static func anchor(in sim: ContainerSimulation) -> TimelineRowID? {
    let layout = LayoutSnapshot(controller: sim.controller)
    let insets = sim.controller.barInsets
    return layout.topAnchor(rulerY: layout.bounds.minY + insets.top, bottomY: layout.bounds.maxY - insets.bottom)?
      .frame.rowID
  }
}
