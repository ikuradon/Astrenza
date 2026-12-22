import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The exception taken: a gap row's and the scan row's fill after many ticks, and the cases where it must not run.
extension LoadRowExceptionTests {
  /// Row `id`'s height in the list's layout.
  static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat? {
    guard let index = sim.controller.indexByID[id], index < sim.controller.layout.count else { return nil }
    return sim.controller.layout.heights[index]
  }

  /// What `batch` added between the post kept in place and the tapped row's lower neighbour: the heights of the rows it
  /// inserted, less those of the rows it removed (`removed`, measured before it), plus `grown`.
  static func added(
    by batch: TimelineApplyBatch, removed: [TimelineRowID: CGFloat], grown: CGFloat = 0, in sim: ContainerSimulation
  ) -> CGFloat {
    let inserted = batch.insertedIDs.compactMap { height($0, in: sim) }.reduce(0, +)
    return inserted - batch.removedIDs.compactMap { removed[$0] }.reduce(0, +) + grown
  }

  /// The gap row a quarter down the screen under the post kept in place, tapped with the finger still read on the list
  /// at the tap and at the next tick (the tap's own touch), its slice answered over many ticks: when the load ends, its
  /// fill applies alone, labelled with the token, and keeps the row's lower neighbour within 1 pt, while the post at the
  /// top moves up by what the fill added. The `ownTouchClearsToken` mutant ends the token at the tap's own touch: the
  /// fill keeps the post at the top, and the lower neighbour moves down.
  @Test(arguments: [nil, CollectionTimelineMutant.ownTouchClearsToken])
  func aGapRowsFillAfterManyTicksKeepsItsLowerNeighbour(mutant: CollectionTimelineMutant?) throws {
    let list = List(mutant: mutant)
    defer { list.sim.tearDown() }
    let heard = Heard(list.source)
    let gap = Gap.gapID
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != gap && list.source.post(anchor) != nil, "a post above is not the row kept")
    let neighbour = try #require(list.below(gap))
    let gapHeight = try #require(Self.height(gap, in: list.sim))
    let anchorBefore = try #require(list.sim.offset(of: anchor))
    let neighbourBefore = try #require(list.sim.offset(of: neighbour))

    list.sim.begin("tap", moving: false)
    list.sim.momentum.isTracking = true
    list.sim.step { list.sim.controller.loadRowTapped(gap) }
    list.sim.step()
    list.sim.momentum.isTracking = false
    list.sim.idle(6)
    list.deliver(Array(Gap.olderPosts[..<6]))
    list.sim.idle(6)
    list.deliver(Array(Gap.olderPosts[6...]))
    let counted = list.batches.count
    list.end(gaps: [Gap.left])
    list.sim.idle(4)

    let applied = list.batchesInserting(Gap.ids(Gap.olderPosts), since: counted)
    try #require(applied.count == 1, "the fill applied in \(applied.count) batches")
    let fill = try #require(applied.first)
    let neighbourMoved = try #require(list.sim.offset(of: neighbour)) - neighbourBefore
    let anchorMoved = try #require(list.sim.offset(of: anchor)) - anchorBefore
    if mutant == .ownTouchClearsToken {
      #expect(heard.ends == [.touch], "the mutant's token ended by \(heard.ends)")
      #expect(list.sim.exceptionHolds == 0 && neighbourMoved > ContainerSimulation.threshold, "the mutant kept it")
      return
    }
    #expect(heard.ends.isEmpty, "the token ended by \(heard.ends)")
    #expect(fill.tapToken != nil && fill.tapTokenRow == gap, "the fill carries no token")
    #expect(Set(fill.insertedIDs).isSubset(of: Set(Gap.ids(Gap.olderPosts) + [Gap.leftID])), "more than the fill")
    #expect(list.sim.exceptionHolds == 1)
    #expect(abs(neighbourMoved) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(neighbourMoved) pt")
    let added = Self.added(by: fill, removed: [gap: gapHeight], in: list.sim)
    #expect(abs(anchorMoved + added) <= ContainerSimulation.threshold, "moved \(anchorMoved) pt, the fill \(added)")
    #expect(heard.fills.last?.exception == true && heard.fills.last?.kept == neighbour)
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// The scan row a quarter down the screen, its read answered many ticks after the tap: the read's posts land below
  /// the row in a batch of their own, the row's lower neighbour stays within 1 pt and the post at the top moves up by
  /// the posts.
  @Test func theScanRowsFillAfterManyTicksKeepsItsLowerNeighbour() throws {
    let window = ScanRowTests.Window(span: 120, holdsReads: true)
    defer { window.sim.tearDown() }
    let heard = Heard(window.source)
    let scan = HomeTimelineSource.scanRowID
    let tap = try window.place(scan) {
      $0.rowMinY - ($0.viewportMinY + ($0.viewportMaxY - $0.viewportMinY) / 4)
    }
    try #require(tap.end == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(window.anchor)
    try #require(anchor != scan, "the scan row is the row the list keeps in place")
    let neighbour = try #require(window.index(scan).map { window.source.rowIDs[$0 + 1] })
    let scanHeight = try #require(Self.height(scan, in: window.sim))
    let anchorBefore = try #require(window.sim.offset(of: anchor))
    let neighbourBefore = try #require(window.sim.offset(of: neighbour))
    var fills: [TimelineApplyBatch] = []
    let observer = window.source.addApplyObserver { batch in
      if batch.filledGaps.contains(scan) { fills.append(batch) }
    }
    defer { window.source.removeApplyObserver(observer) }

    window.sim.begin("tap", moving: false)
    window.sim.step { window.sim.controller.loadRowTapped(scan) }
    window.sim.idle(8)
    try #require(window.heldReads.count == 1, "the tap asked for \(window.heldReads.count) reads")
    window.sim.step { window.answerHeldReads() }
    window.sim.idle(4)

    try #require(fills.count == 1, "the fill applied in \(fills.count) batches")
    let fill = try #require(fills.first)
    #expect(fill.tapToken != nil && fill.tapTokenRow == scan, "the fill carries no token")
    #expect(Set(fill.insertedIDs).isSubset(of: Set(window.loaded)), "the fill's batch inserts more than its posts")
    #expect(heard.ends.isEmpty, "the token ended by \(heard.ends)")
    #expect(window.sim.exceptionHolds == 1)
    let neighbourMoved = try #require(window.sim.offset(of: neighbour)) - neighbourBefore
    #expect(abs(neighbourMoved) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(neighbourMoved) pt")
    let grown = (Self.height(scan, in: window.sim) ?? 0) - (window.index(scan) == nil ? 0 : scanHeight)
    let added = Self.added(by: fill, removed: [scan: scanHeight], grown: grown, in: window.sim)
    let anchorMoved = try #require(window.sim.offset(of: anchor)) - anchorBefore
    #expect(abs(anchorMoved + added) <= ContainerSimulation.threshold, "moved \(anchorMoved) pt, the fill \(added)")
    #expect(window.sim.violations.isEmpty, "\(window.sim.violations.prefix(3))")
  }

  /// A top insert stored with the load's end, and another in the frame after it (the fill's own tick): each applies in
  /// a batch of its own, never in the fill's, and the fill takes the exception. The `exceptionInMixedBatch` mutant
  /// applies the fill with the first, the `exceptionAfterTwoTicks` mutant with the second, both labelled.
  @Test(arguments: [nil, HomeTimelineMutant.exceptionInMixedBatch, .exceptionAfterTwoTicks])
  func whatArrivesAroundTheFillAppliesApart(homeMutant: HomeTimelineMutant?) throws {
    let list = List(homeMutant: homeMutant)
    defer { list.sim.tearDown() }
    let gap = Gap.gapID
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let neighbour = try #require(list.below(gap))
    let neighbourBefore = try #require(list.sim.offset(of: neighbour))
    list.tap()
    list.deliver(Gap.olderPosts)
    let counted = list.batches.count
    let first = Gap.post(Gap.alice, 100_500)
    let second = Gap.post(Gap.alice, 100_600)
    list.end(gaps: [Gap.left], also: [first])
    list.sim.step { list.source.receive([second]) }
    list.sim.idle(4)

    let fills = list.batchesInserting(Gap.ids(Gap.olderPosts), since: counted)
    try #require(fills.count == 1, "the fill applied in \(fills.count) batches")
    let inserted = Set(fills.first?.insertedIDs ?? [])
    #expect(fills.first?.tapTokenRow == gap, "the fill carries no token")
    #expect(
      inserted.contains(HomeTimelineSource.rowID(first.id)) == (homeMutant == .exceptionInMixedBatch),
      "only the mixed batch's fill brings the top insert stored with the end")
    #expect(
      inserted.contains(HomeTimelineSource.rowID(second.id)) == (homeMutant == .exceptionAfterTwoTicks),
      "only the two ticks' fill brings the top insert of its tick")
    guard homeMutant == nil else { return }
    #expect(list.sim.exceptionHolds == 1)
    let neighbourMoved = try #require(list.sim.offset(of: neighbour)) - neighbourBefore
    #expect(abs(neighbourMoved) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(neighbourMoved) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }
}
