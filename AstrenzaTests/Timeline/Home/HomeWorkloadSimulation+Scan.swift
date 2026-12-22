import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The window of the relaunch (decision 0005, "The window's shape"): more posts than the window reads are stored above
/// the saved one while the app is away, so the relaunched list opens on the newest page and the posts around the saved
/// one with the scan row between them. A post stored late inside the span gets no row; the scan row shows the span's
/// stored posts however many of them are unread; a tap loads the end the row's place names (`LoadEnd.at`, the
/// half-screen rule), and the frames while its posts apply are judged like every other (the anchored post within 1 pt):
/// the newer end lands above the row, the older end below it, keeping the row's lower neighbour when the row was the
/// anchor, or, from the upper half with nothing between the tap and the fill, by the upper-half exception (decision
/// 0002, "Gap load, Anchoring").
extension HomeWorkloadSimulation {
  /// The relaunch's notes, stored while the app is away (the same notes the replay trace's relaunch stores): newer than
  /// every post shown, more than the window reads above the saved post.
  func storeWhileAway() {
    let now = World.epoch + worldTime / 1000
    let newest = max(now, source.materializer.order.first?.createdAt ?? now)
    world.storeWhileAway(HomeReplayTrace.relaunchInserts(after: newest))
  }

  /// The source's scan reads and span counts, answered from the world's store at once.
  func answerScans(_ home: HomeTimelineSource) {
    home.scanLoadRequested = { [weak self, weak home] request in
      guard let self, let home else { return }
      do {
        let read = try HomeStoreReads.scan(self.world.store, authors: HomeWorld.follows, request: request)
        self.scanPosts.formUnion(read.page.map { HomeTimelineSource.rowID($0.id) })
        home.scanLoaded(read)
      } catch {
        home.scanFailed("\(error)")
      }
    }
    home.spanCountsRequested = { [weak self, weak home] request in
      guard let self, let home,
        let counts = try? HomeStoreReads.spanCounts(self.world.store, authors: HomeWorld.follows, request: request)
      else { return }
      home.spanCounted(counts, for: request)
    }
  }

  /// What a scan read changed in `batch`, which the tap asked for: its posts, and the rows the batch names as filled
  /// with the scan row (the scan row's removal when the read merged the stretches, a gap row an older end moved among
  /// its posts).
  func isScanChange(_ batch: TimelineApplyBatch, _ id: TimelineRowID) -> Bool {
    batch.filledGaps.contains(HomeTimelineSource.scanRowID)
      && (batch.filledGaps.contains(id) || scanPosts.contains(id))
  }

  /// The stored home posts strictly between the window's stretches and newer than `marker`: what the badge counts of
  /// the span, read from the store apart from the source.
  func storedSpanPosts(newerThan marker: HomeOrder? = nil) -> Int {
    let shape = source.materializer.shape
    guard shape.span != nil, let above = shape.top.lower, let below = shape.lower?.upper else { return 0 }
    let cursor = { (order: HomeOrder) in TimelineCursor(createdAt: order.createdAt, id: order.id) }
    let counted = try? world.store.timelineCount(
      matching: Filter(authors: HomeWorld.follows, kinds: [1, 6]),
      between: TimelineRange(upper: cursor(above), lower: cursor(below)), newerThan: marker.map(cursor),
      unreadRange: nil, cap: .max)
    return counted ?? -1
  }

  /// The stored home posts inside the unread range: what the badge counts of it, read from the store apart from the
  /// source.
  func storedRangePosts() -> Int {
    guard let range = source.unread.range else { return 0 }
    let cursor = { (order: HomeOrder) in TimelineCursor(createdAt: order.createdAt, id: order.id) }
    let counted = try? world.store.timelineCount(
      matching: Filter(authors: HomeWorld.follows, kinds: [1, 6]), between: TimelineRange(), newerThan: nil,
      unreadRange: UnreadRange(upper: cursor(range.upper), lower: cursor(range.lower)), cap: .max)
    return counted ?? -1
  }

  /// The scan exercise, after the relaunch: the badge's tap reads the newest post, a post stored late inside the span
  /// is counted without a row, and the scan row names every post of the span (none unread now); then a tap from each
  /// half of the list, and one on the row the list keeps in place.
  func scanExercise() {
    guard source.index(of: HomeTimelineSource.scanRowID) != nil else {
      sim.record(.workloadMissing, "the relaunch shows no scan row (span \(tally.relaunchSpan))")
      return
    }
    sim.begin("scan jump", moving: false)
    frame(userAction: true) { source.jumpToNewest() }
    frames(5)
    lateSpanPost()
    checkScanCount()
    // The row's top in the upper half and its midpoint not: the newer end (`LoadEnd` decides by the midpoint).
    scanTap(.newer) { visible in visible / 2 - 10 }
    // A quarter down, under the post the list keeps in place: the older end, and the upper-half exception keeps the
    // row's lower neighbour.
    scanTap(.older, exception: true) { visible in visible / 4 }
    // The row the list keeps in place: its top just above the ruler, so the older end keeps its lower neighbour, here
    // by the usual rule, since a touch in the tap's frame ends the tap's token.
    scanTap(.older, touching: true) { _ in -10 }
  }

  /// A post stored late with a time inside the span: no row, nor a late insert waiting; the span's counts are read
  /// again, which updates the scan row.
  private func lateSpanPost() {
    let shape = source.materializer.shape
    guard let above = shape.top.lower, let below = shape.lower?.upper, above.createdAt > below.createdAt + 1 else {
      sim.record(.workloadMissing, "the span has no second for a late post")
      return
    }
    let second = (above.createdAt + below.createdAt) / 2
    let note = HomeWorldPlan.authors[1].sign(createdAt: second, kind: 1, content: "late in the span \(second)")
    sim.begin("late span post", moving: false)
    world.storeLate(note)
    frames(5)
    let id = HomeTimelineSource.rowID(note.id)
    let waiting = source.changes.waitingLate.contains { waiting in
      if case .insert(let inserted, _) = waiting.change { return inserted == note.id }
      return false
    }
    if source.index(of: id) != nil || waiting {
      sim.record(.scanMissed, "\(id.rawValue.prefix(8)) inside the span got a row")
    }
  }

  /// After the badge's tap no post of the span is unread, and the scan row still names every one of them.
  private func checkScanCount() {
    guard case .homeScan(let scan) = source.row(HomeTimelineSource.scanRowID)?.content else {
      sim.record(.scanMissed, "no scan row after the late post")
      return
    }
    let stored = storedSpanPosts()
    if scan.count != min(stored, HomeStoreReads.countCap) {
      sim.record(.scanMissed, "the scan row names \(scan.count), the span holds \(stored)")
    }
  }

  /// Scrolls the scan row's top to `place(visible height)` below the ruler, taps it through the list, and reads still
  /// until its read applied: the end it loaded is the one `LoadEnd.at` names for the row's frame at the tap, and its
  /// posts lie on that side of the row (between the row's neighbours when the stretches merged and the row left). An
  /// older end tapped at the top of the screen keeps the row as the row kept in place; one tapped below it (`exception`)
  /// keeps the row's lower neighbour by the upper-half exception (`checkScanException`). `touching`: `fillOfScanTap`.
  private func scanTap(
    _ expected: HomeLoadEnd, exception: Bool = false, touching: Bool = false, place: (CGFloat) -> CGFloat
  ) {
    let id = HomeTimelineSource.scanRowID
    guard source.index(of: id) != nil else {
      sim.record(.workloadMissing, "no scan row left for the \(expected.rawValue) tap")
      return
    }
    sim.begin("scan-\(expected.rawValue)-scroll", moving: true)
    placeRow(id, place: place)
    sim.begin("scan-\(expected.rawValue)", moving: false)
    guard let tap = sim.controller.loadTap(id) else { return }
    let derived = LoadEnd.at(
      row: RowFrame(rowID: id, minY: tap.rowMinY, height: tap.rowHeight),
      viewport: ProbeViewport(minY: tap.viewportMinY, maxY: tap.viewportMaxY))
    guard derived.rawValue == expected.rawValue else {
      sim.record(.workloadMissing, "the scan row's place names the \(derived) end, the exercise taps the \(expected)")
      return
    }
    let rowsBefore = source.rowIDs
    guard let row = rowsBefore.firstIndex(of: id) else { return }
    let neighbours = (above: row > 0 ? rowsBefore[row - 1] : nil, below: rowsBefore.dropFirst(row + 1).first)
    let postsBefore = scanPosts
    let holdsBefore = sim.olderEndHolds
    let kept = sim.controller.compensationReference()?.id
    let neighbour = neighbours.below.flatMap { below in sim.offset(of: below).map { (id: below, offset: $0) } }
    let (fill, waited) = fillOfScanTap(touching: touching)
    if exception { checkScanException(fill, kept: kept, neighbour: neighbour) }
    frames(5 - waited)
    let end = fill?.end(of: id)
    tally.scanEnds.append(end?.rawValue ?? "none")
    guard let loaded = end else {
      sim.record(.scanMissed, "the scan row's \(expected.rawValue) tap applied nothing")
      return
    }
    if loaded != expected {
      sim.record(.scanMissed, "the scan row's tap loaded the \(loaded.rawValue) end, its place names the \(expected)")
    }
    if expected == .older, !exception, sim.olderEndHolds == holdsBefore {
      sim.record(.workloadMissing, "the older tap's row was not the row the list kept in place")
    }
    checkSides(of: scanPosts.subtracting(postsBefore), loaded: loaded, neighbours: neighbours)
  }

  /// Taps the scan row through the list and reads still, up to five frames, until its fill applied: that batch and the
  /// frames waited for it. `touching`: a finger is on the list for the rest of the tap's frame, which ends the tap's
  /// token before the fill.
  private func fillOfScanTap(touching: Bool) -> (fill: TimelineApplyBatch?, waited: Int) {
    let id = HomeTimelineSource.scanRowID
    var fill: TimelineApplyBatch?
    let observer = source.addApplyObserver { batch in
      if batch.filledGaps.contains(id) { fill = batch }
    }
    defer { source.removeApplyObserver(observer) }
    frame {
      sim.controller.loadRowTapped(id)
      sim.momentum.isTracking = touching
    }
    sim.momentum.isTracking = false
    if touching, sim.controller.tapToken != nil {
      sim.record(.workloadMissing, "the touch did not end the scan tap's token")
    }
    var waited = 0
    while fill == nil, waited < 5 {
      frame()
      waited += 1
    }
    return (fill, waited)
  }

  /// The upper-half exception on the scan row, read right after the frame that applied its fill: the row was not the
  /// row the list kept in place at the tap, and the fill's batch carried the tap's token (the exercise's preconditions,
  /// recorded as missing when they did not hold); the row's lower neighbour stayed within 1 pt.
  private func checkScanException(
    _ fill: TimelineApplyBatch?, kept: TimelineRowID?, neighbour: (id: TimelineRowID, offset: CGFloat)?
  ) {
    let id = HomeTimelineSource.scanRowID
    guard kept != id, let neighbour else {
      sim.record(.workloadMissing, "the upper-half scan tap's row was the row kept, or it had no lower neighbour")
      return
    }
    guard let fill, fill.tapToken != nil, fill.tapTokenRow == id else {
      sim.record(.workloadMissing, "the upper-half scan tap's fill carried no token")
      return
    }
    tally.scanExceptions += 1
    guard let after = sim.offset(of: neighbour.id) else { return }
    let moved = after - neighbour.offset
    if abs(moved) > ContainerSimulation.threshold {
      sim.record(.anchorMoved, "\(neighbour.id.rawValue) below the scan row moved \(moved) pt in the exception")
    }
  }

  /// Scrolls, finger down, until row `id`'s top is `place(visible height)` below the ruler.
  private func placeRow(_ id: TimelineRowID, place: (CGFloat) -> CGFloat) {
    let view = sim.collectionView
    sim.momentum.isTracking = true
    for _ in 0..<120 {
      guard let offset = sim.offset(of: id) else { break }
      let visible = view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom
      let delta = (offset - place(visible)).rounded()
      guard abs(delta) >= 1 else { break }
      let before = view.contentOffset.y
      frame(scroll: max(-600, min(600, delta)))
      if view.contentOffset.y == before { break }
    }
    sim.momentum.isTracking = false
    frames(4)
  }

  /// A read's posts lie on its end's side of the scan row, or, when the row left, between its neighbours.
  private func checkSides(
    of posts: Set<TimelineRowID>, loaded: HomeLoadEnd, neighbours: (above: TimelineRowID?, below: TimelineRowID?)
  ) {
    let rows = source.rowIDs
    let indices = posts.compactMap { rows.firstIndex(of: $0) }
    if indices.count != posts.count {
      sim.record(.scanMissed, "\(posts.count - indices.count) posts of the \(loaded.rawValue) end got no row")
    }
    let upper = neighbours.above.flatMap { rows.firstIndex(of: $0) } ?? -1
    let lower = neighbours.below.flatMap { rows.firstIndex(of: $0) } ?? rows.count
    let row = rows.firstIndex(of: HomeTimelineSource.scanRowID)
    let wrong = indices.filter { index in
      guard index > upper, index < lower else { return true }
      guard let row else { return false }
      return loaded == .newer ? index > row : index < row
    }
    if !wrong.isEmpty {
      sim.record(.scanMissed, "\(wrong.count) posts of the \(loaded.rawValue) end on the other side of the scan row")
    }
  }
}
