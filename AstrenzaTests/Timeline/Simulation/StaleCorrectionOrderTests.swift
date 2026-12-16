import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The idle re-check of stale rows (`measureAhead`) corrects one row per frame in a fixed order, so which
/// height change and compensation happen on a given frame is the same on every run (the stale rows are a
/// set, whose iteration order differs between launches).
@MainActor
@Suite(.serialized)
struct StaleCorrectionOrderTests {
  /// Two visible stale rows: the upper one is corrected first, the other on the next idle frame. The same
  /// choice in every fresh container.
  @Test func visibleStaleRowsAreCorrectedTopFirst() {
    for _ in 0..<3 {
      let order = Self.corrections(stale: { visible in [visible.lowerBound + 2, visible.lowerBound] })
      #expect(order.corrected == [order.stale[1], order.stale[0]], "\(order)")
    }
  }

  /// A stale row one row above the visible rows and one one row below: equally near, the upper one first.
  @Test func equallyNearStaleRowsAreCorrectedUpperFirst() {
    for _ in 0..<3 {
      let order = Self.corrections(stale: { visible in [visible.upperBound, visible.lowerBound - 1] })
      #expect(order.corrected == [order.stale[1], order.stale[0]], "\(order)")
    }
  }

  @Test func correctionPriority() {
    let visible = 10..<15
    let priority = { CollectionTimelineController.correctionPriority($0, visible) }
    #expect(priority(12) < priority(9))
    #expect(priority(9) < priority(15))
    #expect(priority(15) < priority(8))
    #expect(priority(10) < priority(14))
  }

  /// Seed 1 without resolves, e00100 at the ruler: the rows `pick` chooses (from the visible index range) get
  /// 20 pt more than measured, as an announced growth leaves them (cached and laid out, marked stale), then
  /// two idle `measureAhead` calls each correct one. Returns the stale rows and the corrected rows in order.
  private static func corrections(
    stale pick: (Range<Int>) -> [Int]
  ) -> (stale: [TimelineRowID], corrected: [TimelineRowID]) {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    sim.store.resolvesEnabled = false
    sim.store.requestRestore(TimelineAnchor(rowID: TimelineRowID("e00100"), offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(5)
    let controller = sim.controller
    let layout = controller.layout
    guard let cache = controller.heightCache else { return ([], []) }
    let offset = sim.collectionView.contentOffset.y
    let visible = layout.indices(from: offset, to: offset + sim.collectionView.bounds.height)
    let indices = pick(visible)
    let ids = indices.map { controller.ids[$0] }
    // Rows left stale by the setup (the top of the list) are out of measure-ahead's reach, so only the
    // fixture's rows can be picked.
    let reach = sim.collectionView.bounds.height * CollectionTimelineController.aheadScreens
    let ahead = layout.indices(from: offset - reach, to: offset + sim.collectionView.bounds.height + reach)
    let earlier = cache.stale.compactMap { controller.indexByID[$0] }.filter { ahead.contains($0) }
    #expect(earlier.isEmpty, "stale rows within reach before the fixture: \(earlier)")
    controller.preservingAnchor {
      var changes: [Int: CGFloat] = [:]
      for (index, id) in zip(indices, ids) { changes[index] = cache.assume(id, height: layout.heights[index] + 20) }
      layout.updateHeights(changes)
    }
    sim.window.layoutIfNeeded()
    var corrected: [TimelineRowID] = []
    for _ in ids {
      let before = cache.stale
      controller.lastAheadOffset = sim.collectionView.contentOffset.y
      controller.measureAhead()
      corrected += before.subtracting(cache.stale).sorted()
    }
    return (ids, corrected)
  }
}
