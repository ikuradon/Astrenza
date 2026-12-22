import NostrKit

@testable import Astrenza
@testable import TimelineSources

extension ProfileWorkloadSimulation {
  /// The first open of an even seed: the list shows no post, and the end row's load brings the first page in three
  /// batches, the middle posts, then the newer ones (late inserts below the header in a list that shows posts), then
  /// the older ones, each applied at once. When the load ended, no post of it may wait (the `profileEmptyLoadLate`
  /// mutant holds the newer batch under R11).
  func openEmpty() {
    let page = emptyFirstPage
    guard !page.isEmpty else { return }
    emptyFirstPage = []
    sim.begin("empty open", moving: false)
    source.beginEndFill()
    source.setEnd(.loading)
    frames(10)
    let third = page.count / 3
    for batch in [Array(page[third..<(2 * third)]), Array(page[..<third]), Array(page[(2 * third)...])] {
      pagePosts.formUnion(batch.map { HomeTimelineSource.rowID($0.id) })
      frame { source.receive(batch) }
      frames(Int(motion.int64(in: 5...20)))
    }
    frame {
      source.endFillEnded()
      source.setEnd(.more)
    }
    frames(4)
    tally.emptyOpens += 1
    if source.waitingLateCount > 0 {
      sim.record(.workloadMissing, "\(source.waitingLateCount) posts of the empty list's load waited under R11")
    }
  }

  /// The final rows are the header, the accepted posts in their order, and the end row.
  func checkRows() {
    let accepted = source.materializer.order.map { HomeTimelineSource.rowID($0.id) }
    if source.rowIDs != [ProfileListState.headerRowID] + accepted + [HomeTimelineSource.gapRowID] {
      sim.record(.workloadMissing, "\(accepted.count) accepted posts, \(source.rowIDs.count) rows")
    }
  }
}
