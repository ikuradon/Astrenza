import HomeTimeline
import NostrKit
import TimelineRows

/// The scan row (decision 0005, "Restore is an anchor plus a window read around it"): the stored posts between the top
/// stretch and the lower one that no read has loaded, as one fixed-height row, "Show N more posts". A tap loads the
/// next page of them from the end the half-screen rule picks (decision 0002, "Gap load").
public struct HomeScan: Hashable, Sendable {
  public enum Load: Hashable, Sendable {
    case idle
    case loading
    /// The store could not be read: tappable again, with the reason.
    case failed(String)
  }

  /// The span's stored posts as last counted (capped: past 999 the row says "999+").
  public internal(set) var count: Int
  public internal(set) var load = Load.idle

  public init(count: Int, load: Load = .idle) {
    self.count = count
    self.load = load
  }

  /// The most the row names; above it, "999+".
  public static let shownCap = 999

  /// "Show 12 more posts", "Show 999+ more posts", or "Loading posts…" while a load runs.
  public var label: String {
    if load == .loading { return String(localized: "Loading posts…") }
    if count > Self.shownCap { return String(localized: "Show 999+ more posts") }
    return String(localized: "Show \(count) more posts")
  }

  /// The reason line under the label: why the last load failed, else none.
  public var reason: String? {
    if case .failed(let reason) = load { return reason }
    return nil
  }
}

/// Where a row sorts among the home rows, newest first: a post by its order; a gap row at its oldest end, or at the
/// lower edge of the stretch it shows in when its oldest end lies in an unloaded part (`clipped`); the scan row right
/// below the top stretch's lower edge, after the gap rows clipped there. Two gap rows at one place sort the newer first.
struct HomeRowKey: Comparable {
  enum Rank: Int {
    case post
    case gap
    case scan
  }

  let order: HomeOrder
  let rank: Rank
  let lowerBound: Int64

  init(_ order: HomeOrder, rank: Rank = .post, lowerBound: Int64 = 0) {
    self.order = order
    self.rank = rank
    self.lowerBound = lowerBound
  }

  static func < (lhs: HomeRowKey, rhs: HomeRowKey) -> Bool {
    if lhs.order != rhs.order { return lhs.order < rhs.order }
    if lhs.rank != rhs.rank { return lhs.rank.rawValue < rhs.rank.rawValue }
    return lhs.lowerBound > rhs.lowerBound
  }
}

/// A scan read that returned: the end it loaded, the gap rows at the top stretch's lower edge a newer-end page lands
/// above, and those an older-end page moves among its posts.
struct HomeScanFill {
  let end: HomeLoadEnd
  let edgeGaps: [TimelineRowID]
  let moved: [TimelineRowID]
}

/// The span's state in the source: its unread count, the scan row's load, and the reads of its counts.
struct HomeSpanState {
  /// The span's stored posts newer than the read marker, as last counted; read only while the marker lies inside the
  /// span (`spanUnreadCount`).
  var unread = 0
  var load = HomeScan.Load.idle
  /// A batch or a deletion touched the span: its counts are read again once the tick applied (not while a scan read
  /// runs: its own counts come after its page).
  var countsStale = false
  /// The number of the last count read asked; an answer to an earlier one is dropped.
  var countRequest = 0
  /// Scan reads that returned and wait for the next tick.
  var fills: [HomeScanFill] = []
  /// The rows whose place a scan read changed, until its fill applies (`settleScanFill`): the scan row and the gap rows
  /// at the top stretch's lower edge each sort where they show, so what lands meanwhile lands among rows in order.
  var pinned: [TimelineRowID: HomeRowKey] = [:]
  /// The scan row's label or load changed: the row is updated in the next tick.
  var rowChanged = false
  /// The top stretch's lower read cursor while a span exists: the scan row sorts there, also while it waits to leave.
  var edge: HomeOrder?
}

// MARK: The window
extension HomeTimelineSource {
  public static let scanRowID = TimelineRowID("scan")

  /// The window read around the saved post (`HomeStoreReads.window`): the newest page and the lower stretch, with the
  /// scan row between them while the store holds posts there that no read loaded. Its rows apply in the next tick,
  /// appended to the empty list, the scan row with them.
  public func start(_ window: HomeStoreWindow) {
    var update = HomeUpdate()
    update.appended = materializer.start(window.read).compactMap {
      if case .post(let id) = $0 { return id }
      return nil
    }
    update.appendsGap = materializer.closed
    span.unread = window.spanUnread
    span.edge = materializer.shape.span == nil ? nil : materializer.shape.top.lower
    pending.append(update)
    unread.started(newest: materializer.order.first)
  }

  /// The scan row's model now: its count (`spanTotal`; the `rowShowsUnread` mutant shows the span's unread posts) and
  /// its load.
  func scanContent() -> HomeScan {
    let total = materializer.shape.span?.total ?? 0
    return HomeScan(count: mutant == .rowShowsUnread ? spanUnreadCount : total, load: span.load)
  }

  /// The span's posts the unread badge counts: none while the read marker is at or above the top stretch's lower edge
  /// (the reader passed the row: every post behind it is older), all of them while it is at or below the lower
  /// stretch's upper edge, else the count read with the marker. Not after the jump to newest. The `spanNotCounted`
  /// mutant counts none.
  var spanUnreadCount: Int {
    guard mutant != .spanNotCounted, let total = materializer.shape.span?.total, let marker = unread.marker,
      let above = materializer.shape.top.lower, let below = materializer.shape.lower?.upper
    else { return 0 }
    if !(above < marker) { return 0 }
    if !(marker < below) { return total }
    return min(span.unread, total)
  }

  /// The user tapped the scan row: the next page of the span loads from `end`, unless a load runs. The tap is the
  /// user's action: a fallback restore holds no more.
  func loadScan(end: HomeLoadEnd) {
    releaseHeldPosition()
    guard span.load != .loading, let scanLoadRequested, let above = materializer.shape.top.lower,
      let below = materializer.shape.lower?.upper, materializer.beginRead(of: .span, end: end)
    else { return }
    span.load = .loading
    span.rowChanged = true
    // A count asked before this read answers for cursors the read moves: the read's own counts decide.
    span.countRequest += 1
    scanLoadRequested(HomeScanRequest(end: end, above: above, below: below, marker: unread.marker))
  }

  /// A scan read returned (`HomeFeed.scan`): its posts and the span's new counts apply in the next tick as one fill,
  /// held during a momentum. A newer-end page lands above the scan row and every gap row at the top stretch's lower
  /// edge, and names them all as filled; an older-end page lands below them and names the scan row. When nothing is left
  /// between the stretches, they merge and the scan row leaves in the same batch.
  ///
  /// The read changes where the scan row and the gap rows at the top stretch's lower edge sort (the edge moves, or the
  /// stretches merge and the scan row leaves), while they stand where they show until the fill applies. So until then
  /// each sorts where it shows (`HomeSpanState.pinned`): a row sorted by where it belongs while it stands elsewhere
  /// would put what lands by order on the wrong side of it. When the fill applies, they settle before its posts are
  /// placed (`settleScanFill`).
  ///
  /// An older-end page that grows the lower stretch over the oldest end of a gap shown at the top stretch's lower edge
  /// makes that gap reach into the lower stretch, so its row belongs at its oldest end, among the page's posts below the
  /// scan row (`gapPlacement`). The row is part of what the tap brought: in the fill's batch it leaves its place and
  /// comes back there under its next id (`moveGapRows`), both named as filled from the older end. A newer-end page
  /// lands above the gap rows at the edge, which stay right below it wherever they sort now.
  public func scanLoaded(_ read: HomeScanRead) {
    guard materializer.shape.read(of: .span) != nil else { return }
    let edge = gapRowsAtTopEdge()
    let edgeGaps = read.request.end == .newer && mutant != .scanNewerNamesOnlyScan ? edge : []
    let shown = ([Self.scanRowID] + edge).compactMap { id in sortKey(id).map { (id, $0) } }
    let update = materializer.applyRead(
      of: .span, page: read.page, context: read.context, reachedEnd: read.reachedEnd, remaining: read.remaining)
    var moved: [TimelineRowID] = []
    for (id, key) in shown where modelsByID[id] != nil {
      span.pinned[id] = key
      guard read.request.end == .older, mutant != .scanOlderLeavesGapRow,
        case .homeGap(let gap) = modelsByID[id]?.content, gapKey(gap) != key
      else { continue }
      moved.append(id)
    }
    span.unread = read.spanUnread
    span.load = .idle
    span.fills.append(HomeScanFill(end: read.request.end, edgeGaps: edgeGaps, moved: moved))
    if materializer.shape.span != nil { span.edge = materializer.shape.top.lower }
    pending.append(update)
  }

  /// The scan read could not read the store: the row shows why and can be tapped again.
  public func scanFailed(_ reason: String) {
    guard materializer.shape.read(of: .span) != nil else { return }
    materializer.failRead(of: .span)
    span.load = .failed(reason)
    span.rowChanged = true
  }

  /// The span's counts read again (`spanCountsRequested`). An answer to a request a later one, a change to the span
  /// or a scan read overtook is dropped. A count of 0 merges the stretches; the scan row then leaves like a late
  /// removal (R11).
  public func spanCounted(_ counts: HomeSpanCounts, for request: HomeSpanCountRequest) {
    guard request.number == span.countRequest, materializer.shape.span != nil else { return }
    span.unread = counts.unread
    if materializer.spanCounted(counts.total) {
      changes.waitLate(.removeGap(Self.scanRowID), request: nil, time: currentTime)
    } else {
      span.rowChanged = true
    }
    recount()
  }

  /// A batch or a deletion touched the span: its counts are read again (never added to: a post stored between a
  /// window's pages and its counts is counted already). A count read asked before this change may not see it, so its
  /// answer is dropped (`spanCounted`): a count of 0 read before a post was stored in the span would merge the
  /// stretches over that post. The `spanCountIncremental` mutant adds the batch instead; the `staleSpanCount` mutant
  /// keeps the read asked before.
  func spanTouched() {
    guard let total = materializer.shape.span?.total else { return }
    if mutant == .spanCountIncremental {
      materializer.spanCounted(total + 1)
      span.unread += 1
      span.rowChanged = true
      return
    }
    if mutant != .staleSpanCount { span.countRequest += 1 }
    span.countsStale = true
  }

  /// Asks for the span's counts when a batch touched them, unless a scan read runs (its counts come after its page).
  func requestSpanCounts() {
    guard span.countsStale, materializer.shape.read(of: .span) == nil, let spanCountsRequested,
      let above = materializer.shape.top.lower, let below = materializer.shape.lower?.upper
    else { return }
    span.countsStale = false
    span.countRequest += 1
    spanCountsRequested(
      HomeSpanCountRequest(above: above, below: below, marker: unread.marker, number: span.countRequest))
  }

  /// The scan fills that returned since the last tick, as one fill of this tick: their posts, the scan row, and for a
  /// newer-end page the gap rows at the top stretch's lower edge.
  func takeScanFills(_ updates: [HomeUpdate], fill: inout HomeHeldWork) {
    guard !span.fills.isEmpty else { return }
    for update in updates { fill.ids += update.loaded }
    for scan in span.fills {
      fill.scanEnd = scan.end
      for gap in [Self.scanRowID] + scan.edgeGaps + scan.moved where !fill.gaps.contains(gap) { fill.gaps.append(gap) }
      fill.movedGaps += scan.moved
    }
    span.fills = []
  }

  /// Before a scan fill's posts are placed, the rows its reads pinned (`scanLoaded`) sort where they belong again, and
  /// those that no longer stand there leave: the gap rows the fill moves (they come back after the posts,
  /// `moveGapRows`) and, when the stretches merged, the scan row (it leaves in this batch, named as filled). Every row
  /// left is then in order, so each post is placed where its order puts it. The `scanFillUnsettled` mutant places the
  /// posts while the rows are still pinned.
  func settleScanFill(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard work.scanFill != nil else { return }
    for id in work.movedGaps {
      guard case .homeGap(let gap) = modelsByID[id]?.content else { continue }
      removeRow(id, &builder)
      work.movingGaps.append((id, gap))
    }
    guard mutant != .scanFillUnsettled else { return }
    span.pinned = [:]
    if materializer.shape.span == nil { removeRow(Self.scanRowID, &builder) }
  }

  /// The gap rows the scan fill moves, after its posts landed: each comes back where it sorts now under its next id,
  /// named as filled with the scan row.
  func moveGapRows(_ work: inout HomeTickWork, _ builder: inout HomeBatchBuilder) {
    for (id, gap) in work.movingGaps {
      guard let lower = HomeGap.lowerBound(of: id), let key = gapKey(gap) else { continue }
      gapGenerations[lower, default: 0] += 1
      insertGapRow(gap, at: landingIndex(key, from: 0), &builder)
      let next = gapRowID(lowerBound: lower)
      work.filled(next)
      work.movedGapIDs += [id, next]
    }
    if mutant == .scanFillUnsettled, work.scanFill != nil { span.pinned = [:] }
  }

  /// The id of the row gap `lower` shows under (`HomeGap.rowID(lowerBound:generation:)`).
  public func gapRowID(lowerBound lower: Int64) -> TimelineRowID {
    HomeGap.rowID(lowerBound: lower, generation: gapGenerations[lower] ?? 0)
  }

  /// The scan row in this tick's batch: inserted with the first rows; removed when a fill merged the stretches (named
  /// as filled); else updated in place when its count or load changed (its height stays).
  func applyScanRow(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    let shown = modelsByID[Self.scanRowID]
    if materializer.shape.span == nil {
      if work.scanFill != nil, shown != nil { removeRow(Self.scanRowID, &builder) }
      return
    }
    span.edge = materializer.shape.top.lower
    guard let shown else {
      guard let key = scanKey else { return }
      let model = TimelineRowModel(id: Self.scanRowID, content: .homeScan(scanContent()))
      let index = landingIndex(key, from: 0)
      rows.insert(model, at: index)
      modelsByID[model.id] = model
      builder.inserted.append(model.id)
      rebuildIndex()
      span.rowChanged = false
      return
    }
    guard span.rowChanged || work.scanFill != nil else { return }
    span.rowChanged = false
    let content = scanContent()
    if case .homeScan(let current) = shown.content, current == content { return }
    shown.resolve(.homeScan(content))
    builder.updated.insert(Self.scanRowID)
  }

  /// Whether this tick's batch has scan row work: the row to insert, or its count or load changed.
  var scanRowPending: Bool {
    guard materializer.shape.span != nil else { return false }
    return modelsByID[Self.scanRowID] == nil || span.rowChanged
  }

  /// Where the scan row sorts: right below the top stretch's lower edge, after the gap rows clipped there.
  var scanKey: HomeRowKey? {
    (materializer.shape.span == nil ? span.edge : materializer.shape.top.lower).map { HomeRowKey($0, rank: .scan) }
  }

  /// The gap rows shown at the top stretch's lower edge (their oldest end lies in the span).
  func gapRowsAtTopEdge() -> [TimelineRowID] {
    guard let edge = materializer.shape.top.lower, materializer.shape.span != nil else { return [] }
    return rows.compactMap { row in
      guard case .homeGap(let gap) = row.content, let key = gapKey(gap) else { return nil }
      return key.order == edge ? row.id : nil
    }
  }
}

// MARK: Gap rows with the window
extension HomeTimelineSource {
  /// Where a gap row of `range` shows, and the part of its range a tap loads (decision 0002, "Gaps"), or `nil` when it
  /// overlaps no loaded stretch. It shows in the lowest stretch its range overlaps (a hole that overlaps two stretches
  /// has one row, in the lower one): at its oldest end when that lies inside the stretch, else at the stretch's lower
  /// edge; a tap loads only the part inside that stretch.
  func gapPlacement(_ range: ClosedRange<Int64>) -> (key: HomeRowKey, loads: ClosedRange<Int64>)? {
    let natural = HomeGapKeys.key(range.lowerBound)
    let shape = materializer.shape
    // The edge the tail faces: the oldest post shown while older posts stay in the store, else none.
    let tailEdge = materializer.closed ? materializer.order.last : nil
    var stretches: [(upper: HomeOrder?, lower: HomeOrder?)] = []
    if let below = shape.lower?.upper {
      stretches = [(below, tailEdge), (nil, shape.top.lower)]
    } else {
      stretches = [(nil, tailEdge)]
    }
    for (upper, lower) in stretches {
      let top = upper?.createdAt ?? .max
      let bottom = lower?.createdAt ?? .min
      guard range.upperBound >= bottom, range.lowerBound <= top else { continue }
      let loads = max(range.lowerBound, bottom)...min(range.upperBound, top)
      if let lower, lower < natural {
        return (HomeRowKey(lower, rank: .gap, lowerBound: range.lowerBound), loads)
      }
      return (HomeRowKey(natural, rank: .gap, lowerBound: range.lowerBound), loads)
    }
    return nil
  }

  /// Where a gap row sorts now (`gapPlacement`); `nil` when it overlaps no loaded stretch.
  func gapKey(_ gap: HomeGap) -> HomeRowKey? {
    gapPlacement(gap.range)?.key
  }
}
