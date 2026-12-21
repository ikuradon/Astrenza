import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Gap rows with the window (decision 0002, "Gaps"): a gap row shows only where its range overlaps a loaded stretch,
/// at its oldest end inside the stretch or at the stretch's lower edge; a hole over two stretches has one row, in the
/// lower one; a tap loads only the part of the range inside the row's stretch, from the end the list picked.
@MainActor
struct HomeWindowGapTests {
  /// 1,050 posts, the saved one at second 200: the newest page 1050...951, the span 950...701, the lower stretch
  /// 700...201 and the saved post with 99 below it (200...101); older posts stay in the store (the tail).
  private static let world: HomeWindowWorld = {
    let world = HomeWindowWorld()
    world.notes(1...1_050)
    return world
  }()

  private func open(
    gaps: [ClosedRange<Int64>], mutant: HomeTimelineMutant? = nil
  ) throws -> (HomeTimelineSource, () -> [(TimelineRowID, ClosedRange<Int64>)]) {
    let world = Self.world
    let saved = world.store.events(matching: Filter(kinds: [1], since: 200, until: 200))[0]
    let source = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
    _ = TimelineOrderWatch(source, recordsIssues: mutant == nil)
    let (window, restore) = try HomeStoreReads.restoringWindow(
      world.store, authors: world.authors,
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    world.answer(source)
    var loads: [(TimelineRowID, ClosedRange<Int64>)] = []
    source.gapLoadRequested = { id, range, _ in loads.append((id, range)) }
    source.showGaps(gaps)
    source.start(window)
    if let restore { source.restore(restore) }
    source.tick(now: 1)
    return (source, { loads })
  }

  /// The row right above a gap row.
  private func above(_ id: TimelineRowID, in source: HomeTimelineSource) -> TimelineRowID? {
    guard let index = source.index(of: id), index > 0 else { return nil }
    return source.rowIDs[index - 1]
  }

  private func post(at second: Int64) -> TimelineRowID {
    HomeTimelineSource.rowID(Self.world.store.events(matching: Filter(kinds: [1], since: second, until: second))[0].id)
  }

  @Test func aGapInsideAStretchShowsAtItsOldestEndAndLoadsItsRange() throws {
    let range: ClosedRange<Int64> = 960...1_000
    let (source, loads) = try open(gaps: [range])
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    #expect(above(id, in: source) == post(at: 960))
    source.loadGap(id, end: .newer)
    #expect(loads().map(\.1) == [range])
  }

  /// Its oldest end lies in the span: the row shows at the top stretch's lower edge, above the scan row, and a tap
  /// loads only the part inside the top stretch.
  @Test func aGapEndingInTheSpanIsClippedAtTheTopStretchsLowerEdge() throws {
    let range: ClosedRange<Int64> = 900...980
    let (source, loads) = try open(gaps: [range])
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    #expect(above(id, in: source) == post(at: 951))
    #expect(source.index(of: HomeTimelineSource.scanRowID) == source.index(of: id).map { $0 + 1 })
    source.loadGap(id, end: .newer)
    #expect(loads().map(\.1) == [951...980])
  }

  /// A hole that overlaps both stretches has one row, in the lower one, and its tap loads the lower stretch's part.
  @Test func aHoleOverTwoStretchesHasOneRowInTheLowerOne() throws {
    let range: ClosedRange<Int64> = 600...1_000
    let (source, loads) = try open(gaps: [range])
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    #expect(source.rowIDs.filter { HomeGap.lowerBound(of: $0) != nil } == [id])
    #expect(above(id, in: source) == post(at: 600))
    source.loadGap(id, end: .newer)
    #expect(loads().map(\.1) == [600...700])
  }

  /// A gap wholly in the span or wholly below the window has no row; one whose oldest end lies below the window shows
  /// at the window's lower edge (above the row that closes it), and loads only the window's part.
  @Test func aGapOverNoLoadedStretchHasNoRowAndOneBelowTheWindowIsClipped() throws {
    let (source, loads) = try open(gaps: [750...900, 10...50, 50...150])
    #expect(source.index(of: HomeGap.rowID(lowerBound: 750)) == nil)
    #expect(source.index(of: HomeGap.rowID(lowerBound: 10)) == nil)
    let clipped = HomeGap.rowID(lowerBound: 50)
    #expect(above(clipped, in: source) == post(at: 101))
    #expect(source.rowIDs.last == HomeTimelineSource.gapRowID)
    source.loadGap(clipped, end: .newer)
    #expect(loads().map(\.1) == [101...150])
  }

  /// A gap row takes either end like the scan row: an older end asks the part inside the row's stretch, clipped as for
  /// the newer end, as a slice of the row's span from that part's oldest end.
  @Test func aGapRowTakesTheOlderEndAsTheScanRowDoes() throws {
    let range: ClosedRange<Int64> = 900...980
    let (source, loads) = try open(gaps: [range])
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    #expect(source.acceptsOlderEnd(for: id))
    #expect(source.acceptsOlderEnd(for: HomeTimelineSource.scanRowID))
    source.loadGap(id, end: .older)
    #expect(loads().map(\.1) == [951...980])
    #expect(source.gapEnds.loads[range.lowerBound]?.slice == 951...980)
  }

  /// A newer-end scan fill lands above the gap rows at the top stretch's lower edge and names them as filled with the
  /// scan row, so a gap row there kept as the reference keeps the post above it (the `scanNewerNamesOnlyScan` mutant
  /// names the scan row alone); an older-end fill names the scan row alone, with its end.
  @Test(arguments: [nil, HomeTimelineMutant.scanNewerNamesOnlyScan])
  func aNewerScanFillNamesTheGapRowsAtTheEdge(mutant: HomeTimelineMutant?) throws {
    let range: ClosedRange<Int64> = 900...980
    let (source, _) = try open(gaps: [range], mutant: mutant)
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    source.tick(now: 2)
    let batch = try #require(batches.last)
    if mutant == nil {
      #expect(batch.filledGaps == [HomeTimelineSource.scanRowID, id])
    } else {
      #expect(batch.filledGaps == [HomeTimelineSource.scanRowID])
    }
    #expect(batch.end(of: HomeTimelineSource.scanRowID) == .newer)
    // The page landed above the gap row, which now shows at its oldest end inside the top stretch.
    #expect(above(id, in: source) == post(at: 900))
    source.loadGap(HomeTimelineSource.scanRowID, end: .older)
    source.tick(now: 3)
    let older = try #require(batches.last)
    #expect(older.filledGaps == [HomeTimelineSource.scanRowID])
    #expect(older.end(of: HomeTimelineSource.scanRowID) == .older)
  }
}
