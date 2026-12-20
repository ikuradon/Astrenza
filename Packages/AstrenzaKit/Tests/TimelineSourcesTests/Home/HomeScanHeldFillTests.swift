import Foundation
import HomeTimeline
import Testing
import TimelineRows

@testable import TimelineSources

/// A scan fill that returns while the list decelerates is held like a gap load (decision 0002, "Hold during momentum"):
/// no row changes until the momentum ends, and then one batch applies the whole fill, naming the scan row's end and the
/// gap rows it fills or moves, with every row in order. An older end that grows the lower stretch over the clipped gap
/// row's oldest end moves that row in the same batch, under its next id. The `scanHeldFillLosesEnd` mutant releases
/// the fill without its end and the rows it moves, so the batch names no end.
@MainActor
struct HomeScanHeldFillTests {
  typealias World = HomeScanGapRowTests.World

  @Test(arguments: [HomeLoadEnd.newer, .older], [nil, HomeTimelineMutant.scanHeldFillLosesEnd])
  func aScanFillHeldDuringAMomentumAppliesWholeWhenItEnds(end: HomeLoadEnd, mutant: HomeTimelineMutant?) throws {
    let scan = HomeTimelineSource.scanRowID
    let world = World(span: 120, gapLower: 8_050, mutant: mutant)
    let gap = try world.gapRow()
    let hold = FakeHold()
    world.source.growthHold = hold
    hold.decelerating = true
    world.source.tick(now: 2)
    let rows = world.source.rowIDs
    let applied = world.batches.count

    world.source.loadGap(scan, end: end)
    for now in 3...5 { world.source.tick(now: Double(now)) }
    #expect(world.source.rowIDs == rows, "a row changed during the momentum")
    #expect(
      world.batches.dropFirst(applied).allSatisfy {
        $0.insertedIDs.isEmpty && $0.removedIDs.isEmpty && $0.filledGaps.isEmpty
      }, "a batch during the momentum changed the rows")

    hold.decelerating = false
    world.source.tick(now: 6)
    let fills = world.batches.dropFirst(applied).filter { $0.filledGaps.contains(scan) }
    #expect(fills.count == 1)
    let batch = try #require(fills.first)
    guard mutant == nil else {
      #expect(batch.filledEnds[scan] == nil, "the mutant kept the fill's end")
      return
    }
    #expect(batch.filledEnds[scan] == end)
    #expect(Set(batch.removedIDs).isDisjoint(with: batch.insertedIDs))
    #expect(world.isInOrder())
    if end == .newer {
      #expect(batch.filledGaps == [scan, gap])
      #expect(try world.gapRow() == gap)
      #expect(world.labels == World.posts(20_000, 8_100) + ["gap", "scan"] + World.posts(6_000, 100))
    } else {
      let moved = try world.gapRow()
      #expect(moved != gap && HomeGap.lowerBound(of: moved) == HomeGap.lowerBound(of: gap))
      #expect(batch.filledGaps == [scan, gap, moved])
      #expect(batch.filledEnds[gap] == .older && batch.filledEnds[moved] == .older)
      #expect(batch.removedIDs.contains(gap) && batch.insertedIDs.contains(moved))
      #expect(
        world.labels
          == World.posts(20_000, 18_100) + ["scan"] + World.posts(16_000, 8_100) + ["gap"] + World.posts(8_000, 100))
    }
  }
}
