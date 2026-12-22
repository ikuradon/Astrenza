import Foundation
import HomeTimeline
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// What the home replay records of a tap token's fill for the strict checker: the list's own ruler and viewport in the
/// samples, and what the fill added, measured apart from the two rows it is compared with.
@MainActor
@Suite(.serialized)
struct TapTokenRecordTests {
  typealias List = GapEndTests.GapList
  typealias Gap = GapEndTests
  typealias Rows = HomeReplayTokenState.Rows

  /// A change of the list's insets that moves no row, as the replay makes it to end a token, changes the recorded area;
  /// taken back, the area is the same to the bit, also after the list scrolled.
  @Test func anInsetChangeChangesTheRecordedArea() throws {
    let list = List()
    defer { list.sim.tearDown() }
    let view = list.sim.collectionView
    let before = try #require(HomeReplayHarness.listArea(view))
    let gap = try #require(list.sim.offset(of: Gap.gapID))
    #expect(before.maxY > before.minY && before.rulerY == before.minY)

    view.contentInset.bottom += 1
    let taller = try #require(HomeReplayHarness.listArea(view))
    #expect(abs(before.maxY - taller.maxY - 1) < 0.001 && taller.rulerY == before.rulerY)
    #expect(list.sim.offset(of: Gap.gapID) == gap, "the inset change moved a row")
    view.contentInset.bottom -= 1
    #expect(HomeReplayHarness.listArea(view) == before)

    list.sim.beginSetup("scroll")
    list.sim.step(scroll: 1_234)
    #expect(HomeReplayHarness.listArea(view) == before)
  }

  /// A real exception: what the fill added, from the heights of the rows its batch names, is how far the post at the top
  /// moved up.
  @Test func whatAFillAddedIsHowFarThePostAtTheTopMoved() throws {
    let list = List()
    defer { list.sim.tearDown() }
    let heard = LoadRowExceptionTests.Heard(list.source)
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    let kept = try #require(list.below(Gap.gapID))
    let top = try #require(list.sim.offset(of: anchor))
    list.tap()
    list.deliver(Gap.olderPosts)
    let rows = Rows(ids: list.sim.controller.ids, heights: list.sim.controller.layout.heights)
    list.end(gaps: [Gap.left])
    list.sim.idle(4)

    try #require(heard.fills.count == 1 && heard.fills.first?.exception == true, "no exception ran")
    let batch = try #require(list.batches.last { $0.filledGaps.contains(Gap.gapID) })
    let before = HomeReplayTokenState.Before(batch: batch, anchor: anchor, offsets: [:], rows: rows)
    let after = Rows(ids: list.sim.controller.ids, heights: list.sim.controller.layout.heights)
    let added = try #require(before.added(from: anchor, to: kept, after: after))
    let moved = try #require(list.sim.offset(of: anchor)) - top
    #expect(added > ContainerSimulation.threshold)
    #expect(abs(moved + added) <= ContainerSimulation.threshold, "moved \(moved) pt, the fill added \(added) pt")
  }

  /// A row between the two that grew in the fill's update without being part of the fill is not counted as the fill's,
  /// while the distance between the two rows has it: the checker sees the difference. The tapped row's own change, a row
  /// that left and rows outside the two are told apart.
  @Test func aRowThatGrewBesideTheFillIsNotTheFills() throws {
    let ids = ["above", "top", "other", "row", "gone", "kept"].map { TimelineRowID($0) }
    var batch = TimelineApplyBatch(
      time: 0, rowIDs: ["new-top", "above", "top", "other", "row", "a", "b", "kept"].map { TimelineRowID($0) },
      insertedIDs: ["new-top", "a", "b"].map { TimelineRowID($0) }, removedIDs: [TimelineRowID("gone")],
      updatedIDs: [], heightChanges: [:])
    batch.tapTokenRow = TimelineRowID("row")
    let (top, kept) = (TimelineRowID("top"), TimelineRowID("kept"))
    let before = HomeReplayTokenState.Before(
      batch: batch, anchor: top, offsets: [:], rows: Rows(ids: ids, heights: [70, 100, 90, 52, 30, 80]))
    let grown = Rows(ids: batch.rowIDs, heights: [60, 70, 100, 110, 50, 200, 40, 80])
    // 200 + 40 inserted, 30 removed, the tapped row 2 shorter; the 20 pt of "other" are not the fill's.
    #expect(before.added(from: top, to: kept, after: grown) == 208)
    let distance: (Rows) -> CGFloat = { rows in rows.heights(from: top, to: kept)?.values.reduce(0, +) ?? 0 }
    #expect(distance(grown) - distance(before.rows) == 228)
    #expect(before.added(from: kept, to: top, after: grown) == nil)
  }
}
