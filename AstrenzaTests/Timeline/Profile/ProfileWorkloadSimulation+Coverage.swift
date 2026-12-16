import CoreGraphics
import HomeTimeline
import NostrKit
import StoreCore
import SyncCore
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The profile workload's coverage (decision 0002, "Profiles"): the author's posts' coverage as the profile's model
/// reads it (`ProfileCoverage`), holes that appear below a stretch it gains while the list is read and while it
/// decelerates (gap rows, late inserts at the hole's oldest end, below the hole's shown posts), the gap rows' taps and what their loads bring
/// (a fill the tap asked for; every second one fails), and, in even seeds, the empty list's first open, whose load the
/// end row's fill shows at once.
struct ProfileWorkloadCoverage {
  var coverage = ProfileCoverage()
  var covered: [ClosedRange<Int64>] = []
  /// The gap row loading.
  var load: GapLoad?
  /// A gap row's load: the row, its range and the frame its load ends in.
  struct GapLoad {
    let id: TimelineRowID
    let range: ClosedRange<Int64>
    let due: Int
  }
  /// The posts the gap loads brought, by the gap row they filled.
  var loaded: [TimelineRowID: Set<TimelineRowID>] = [:]
  /// The posts the empty list's first open brings, newest first; empty once given.
  var firstPage: [Event] = []
}

extension ProfileWorkloadSimulation {
  /// The times of the posts the list holds.
  private var shownTimes: [Int64] { source.materializer.order.map(\.createdAt) }

  /// The coverage read again, and the gap rows it leaves handed to the list.
  func takeCoverage(_ covered: [ClosedRange<Int64>]) {
    coverageState.covered = ClosedRange.merged(covered)
    _ = coverageState.coverage.take(coverageState.covered)
    source.showGaps(coverageState.coverage.gaps(shown: shownTimes))
  }

  /// An older page cut at its limit: its posts proven down to the second after `oldest`.
  func coverOlder(down oldest: Int64) {
    guard let floor = coverageState.covered.first?.lowerBound, oldest + 1 < floor else { return }
    takeCoverage(coverageState.covered + [(oldest + 1)...floor])
  }

  // MARK: The empty first open

  /// The first open of an even seed: the list shows no post, and the end row's load brings the first page in three
  /// batches, the middle posts, then the newer ones (late inserts below the header in a list that shows posts), then
  /// the older ones, each applied at once. When the load ended, no post of it may wait (the `profileEmptyLoadLate`
  /// mutant holds the newer batch under R11).
  func openEmpty() {
    let page = coverageState.firstPage
    guard !page.isEmpty else { return }
    coverageState.firstPage = []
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
    // Cut at its limit, it claims from the second after its oldest post; the newer half came without a claim.
    if let oldest = page.last?.createdAt { takeCoverage([(oldest + 1)...page[page.count / 2].createdAt]) }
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

  // MARK: Holes

  /// A hole below a stretch the coverage gains above its top: the list shows posts newer than its coverage (stored
  /// without a claim), and a page cut at its limit claims from the second after its oldest post, one to three posts
  /// above the newest covered one, up to a post one to three posts newer. The hole, from just above the newest covered
  /// post up to the cut post's second, gets a gap row just above that covered post, below the hole's shown posts. The
  /// coverage a list saw only grows (`ProfileCoverage`), so a hole appears no other way. `false` when the list shows
  /// no post above its coverage to cut.
  private func cutHole() -> Bool {
    let order = source.materializer.order
    guard let top = coverageState.covered.last?.upperBound,
      let frontier = order.firstIndex(where: { $0.createdAt <= top }), frontier >= 2
    else { return false }
    let cut = max(1, frontier - Int(motion.int64(in: 1...3)))
    let newer = max(0, cut - Int(motion.int64(in: 1...3)))
    let (lower, upper) = (order[cut].createdAt + 1, order[newer].createdAt)
    guard top < order[cut].createdAt, lower <= upper else { return false }
    takeCoverage(coverageState.covered + [lower...upper])
    tally.holes += 1
    return true
  }

  /// The newest covered post, where the next hole's gap row goes.
  private var frontier: TimelineRowID? {
    guard let top = coverageState.covered.last?.upperBound else { return nil }
    return source.materializer.order.first { $0.createdAt <= top }.map { HomeTimelineSource.rowID($0.id) }
  }

  /// A hole appears while the list is read: its gap row waits while its position is on screen (R11).
  func holeWhileReading() {
    if let frontier {
      sim.begin("hole scroll", moving: true)
      scrollOnScreen(frontier)
    }
    sim.begin("hole", moving: false)
    frames(Int(motion.int64(in: 5...20)))
    _ = cutHole()
    frames(Int(motion.int64(in: 20...60)))
  }

  /// A hole appears while the list decelerates: its gap row waits for the momentum's end.
  func holeDuringFling() {
    let at = Int(motion.int64(in: 1...8))
    fling { coasted in
      guard coasted == at, self.cutHole() else { return }
      self.tally.holesDuringMomentum += 1
    }
  }

  // MARK: Gap taps

  /// A gap row's tap, after scrolling it on screen: its load ends after a seeded number of frames, bringing posts of
  /// its range (a fill, named in the batch); every second load fails and leaves the row tappable.
  func tapGap() {
    let gaps = source.rowIDs.filter { HomeGap.lowerBound(of: $0) != nil }
    guard !gaps.isEmpty, coverageState.load == nil, source.loadingGaps.isEmpty else { return holeWhileReading() }
    let id = gaps[Int(motion.int64(in: 0...Int64(gaps.count - 1)))]
    sim.begin("gap scroll", moving: true)
    scrollOnScreen(id)
    sim.begin("gap tap", moving: false)
    guard onScreen(id) else {
      frames(10)
      return
    }
    tally.gapTaps += 1
    frame(userAction: true) { source.loadGap(id) }
    var waited = 0
    while coverageState.load != nil || !source.loadingGaps.isEmpty, waited < 600 {
      frame()
      waited += 1
    }
    frames(10)
  }

  /// The source's gap row tap.
  func startGapLoad(_ id: TimelineRowID, _ range: ClosedRange<Int64>) {
    coverageState.load = .init(id: id, range: range, due: tally.frames + Int(motion.int64(in: 10...60)))
  }

  /// Ends the gap load when it is due, in the frame's changes.
  func answerGapLoad() {
    guard let load = coverageState.load, tally.frames >= load.due else { return }
    coverageState.load = nil
    if tally.gapTaps % 2 == 0 {
      tally.gapFailures += 1
      source.gapLoadEnded(load.id, failure: "No relay answered", gaps: coverageState.coverage.gaps(shown: shownTimes))
      return
    }
    let width = load.range.upperBound - load.range.lowerBound
    let count = min(Int(width) + 1, Int(feed.int64(in: 1...3)))
    let times = Set((0..<count).map { _ in load.range.lowerBound + feed.int64(in: 0...width) })
    let posts = times.sorted(by: >).map { post(at: $0) }
    coverageState.loaded[load.id, default: []].formUnion(posts.map { HomeTimelineSource.rowID($0.id) })
    tally.gapPosts += posts.count
    source.receive(posts)
    coverageState.covered = ClosedRange.merged(coverageState.covered + [load.range])
    _ = coverageState.coverage.take(coverageState.covered)
    source.gapLoadEnded(load.id, failure: nil, gaps: coverageState.coverage.gaps(shown: shownTimes))
  }

  /// What a gap row's load changed in `batch`, which the tap asked for: the posts it brought, and the row's removal.
  func isGapLoadChange(_ batch: TimelineApplyBatch, _ id: TimelineRowID) -> Bool {
    batch.filledGaps.contains { gap in id == gap || coverageState.loaded[gap]?.contains(id) == true }
  }

  /// Moves the content in finger frames until the row is in the middle of the screen.
  private func scrollOnScreen(_ id: TimelineRowID) {
    sim.momentum.isTracking = true
    defer {
      sim.momentum.isTracking = false
      frames(4)
    }
    let view = sim.collectionView
    for _ in 0..<80 {
      guard let index = sim.controller.indexByID[id], index < sim.controller.layout.count else { return }
      let visible = view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom
      let delta = (sim.controller.layout.top(of: index) - visible / 2 - sim.controller.rulerY).rounded()
      guard abs(delta) >= 1 else { return }
      let before = view.contentOffset.y
      frame(scroll: max(-600, min(600, delta)))
      if view.contentOffset.y == before { return }
    }
  }

  /// Every gap row sits below the posts of its range and above older posts, and the final rows are the header, the
  /// accepted posts in their order with the gap rows among them, and the end row.
  func checkRows() {
    let ids = source.rowIDs
    for (index, id) in ids.enumerated() {
      guard let lower = HomeGap.lowerBound(of: id) else { continue }
      let above = ids[..<index].compactMap { source.post($0) }.last
      let below = ids[(index + 1)...].compactMap { source.post($0) }.first
      if let above, above.createdAt < lower { sim.record(.gapMisplaced, "\(id.rawValue) below \(above.createdAt)") }
      if let below, below.createdAt >= lower { sim.record(.gapMisplaced, "\(id.rawValue) above \(below.createdAt)") }
    }
    let shown = ids.filter {
      $0 != ProfileListState.headerRowID && $0 != HomeTimelineSource.gapRowID && HomeGap.lowerBound(of: $0) == nil
    }
    let accepted = source.materializer.order.map { HomeTimelineSource.rowID($0.id) }
    if shown != accepted || ids.first != ProfileListState.headerRowID || ids.last != HomeTimelineSource.gapRowID {
      sim.record(.workloadMissing, "\(accepted.count) accepted posts, \(shown.count) shown, or the frame rows moved")
    }
  }
}
