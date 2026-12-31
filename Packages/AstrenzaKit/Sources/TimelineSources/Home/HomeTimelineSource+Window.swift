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
/// above the lower stretch's upper read cursor, before the posts of that order (`HomeTimelineSource.scanKey`). Two gap
/// rows at one place sort the newer first.
struct HomeRowKey: Comparable {
  enum Rank: Int {
    case scan
    case post
    case gap
    #if DEBUG
      /// The scan row of the `scanKeyAtTopEdge` mutants: right below the top stretch's lower edge, after the gap rows
      /// clipped there.
      case scanAfterGaps
    #endif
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
/// above, those an older-end page moves among its posts, and the gaps (by lower bound) whose rows its page makes show.
struct HomeScanFill {
  let end: HomeLoadEnd
  let edgeGaps: [TimelineRowID]
  let moved: [TimelineRowID]
  let exposed: [Int64]
  /// The tap token of the tap that started the read (`nil`: none).
  var token: Int?
}

/// The span's state in the source: its unread count, the scan row's load, and the reads of its counts.
struct HomeSpanState {
  /// The span's stored posts newer than the read marker that the account did not write, as last counted
  /// (`spanUnreadCount`).
  var unread = 0
  var load = HomeScan.Load.idle
  /// A batch or a deletion touched the span: its counts are read again once the tick applied (not while a scan read
  /// runs: its own counts come after its page).
  var countsStale = false
  /// The number of the last count read asked; an answer to an earlier one is dropped.
  var countRequest = 0
  /// Scan reads that returned and wait for the next tick.
  var fills: [HomeScanFill] = []
  /// The span as it was before a scan read whose posts have not landed yet (they wait for the next tick, for a tick of
  /// their own, or for a momentum's end): what the list still shows (`shownSpan`).
  var waiting: HomeShownSpan?
  /// The tap token of the tap that started the running read.
  var readToken: Int?
  /// The gaps, by lower bound, whose rows a returned scan fill brings (`scanLoaded`, `reserveGapsForScanFill`), until it
  /// applies: they are no late inserts meanwhile.
  var exposedGaps: Set<Int64> = []
  /// The gap rows an older-end scan read moved, until its fill applies (`settleScanFill`): each sorts where it shows (at
  /// the top stretch's lower edge), so what lands meanwhile lands among rows in order.
  var pinned: [TimelineRowID: HomeRowKey] = [:]
  /// The scan row's label or load changed: the row is updated in the next tick.
  var rowChanged = false
  /// The lower stretch's upper read cursor while a span exists, and after the stretches merged: the scan row sorts
  /// right above it, also while it waits to leave.
  var edge: HomeOrder?
  #if DEBUG
    /// The top stretch's lower read cursor, where the `scanKeyAtTopEdge` mutants sort the scan row.
    var topEdge: HomeOrder?
  #endif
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
    noteSpanEdges()
    pending.append(update)
    unread.started(newest: materializer.order.first)
    startEnd(at: window.place, downTo: window.floor)
    wait(for: window.waiting)
    check(window.read.muted)
  }

  /// The scan row's model now: its count (the `rowShowsUnread` mutant shows the span's unread posts) and its load; while
  /// a read's posts wait for the batch that lands them, as before the read, loading (`shownSpan`).
  func scanContent() -> HomeScan {
    let total = shownSpan?.total ?? 0
    return HomeScan(
      count: mutant == .rowShowsUnread ? spanUnreadCount : total, load: span.waiting == nil ? span.load : .loading)
  }

  /// The span's posts the unread badge counts: none while the read marker is at or above the top stretch's lower edge
  /// (the reader passed the row: every post behind it is older), else the count read with the marker, which leaves the
  /// account's own out. Not after the jump to newest. The span is the one the list shows (`shownSpan`). The
  /// `spanNotCounted` mutant counts none.
  var spanUnreadCount: Int {
    guard mutant != .spanNotCounted, let shown = shownSpan, let marker = unread.marker else { return 0 }
    if !(shown.above < marker) { return 0 }
    return min(shown.unread, shown.total)
  }

  /// The user tapped the scan row: the next page of the span loads from `end`, unless a load runs or the posts of the last
  /// one still wait for their tick, carrying the tap's token. The tap is the user's action: a fallback restore holds no more.
  func loadScan(end: HomeLoadEnd, token: Int? = nil) {
    releaseHeldPosition()
    guard span.load != .loading, span.waiting == nil, let scanLoadRequested, let above = materializer.shape.top.lower,
      let below = materializer.shape.lower?.upper, materializer.beginRead(of: .span, end: end)
    else { return }
    span.readToken = end == .older ? token : nil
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
  /// The read changes where rows sort while they stand where they show until the fill applies, and every row must stay
  /// in order meanwhile (what lands is placed by a binary search over the rows). The scan row sorts right above the
  /// lower stretch's upper read cursor (`scanKey`): a newer-end page leaves that cursor, and an older-end page moves it
  /// up past posts that are not shown yet, so the scan row's key never passes a row it stands next to, also when the
  /// stretches merge. The gap rows at the top stretch's lower edge stay between the top stretch's posts and the scan row
  /// wherever they sort now, except those an older-end page moves.
  ///
  /// An older-end page that grows the lower stretch over the oldest end of a gap shown at the top stretch's lower edge
  /// makes that gap reach into the lower stretch, so its row belongs at its oldest end, among the page's posts below the
  /// scan row (`gapPlacement`). The row is part of what the tap brought: in the fill's batch it leaves its place and
  /// comes back there under its next id (`moveGapRows`), both named as filled from the older end. Until then it sorts
  /// where it shows (`HomeSpanState.pinned`), and in that batch it leaves before anything lands (`settleScanFill`). A
  /// newer-end page lands above the gap rows at the edge.
  ///
  /// A gap the sync reports entirely inside the span has no row. When the page makes it overlap a stretch, its row is
  /// part of what the tap brought too: it lands in the fill's batch, named as filled from the fill's end
  /// (`insertExposedGaps`), and is no late insert meanwhile; so is one first reported before that batch
  /// (`reserveGapsForScanFill`).
  public func scanLoaded(_ read: HomeScanRead) {
    guard materializer.shape.read(of: .span) != nil else { return }
    noteWaitingScan()
    let edge = gapRowsAtTopEdge()
    let edgeGaps = read.request.end == .newer && mutant != .scanNewerNamesOnlyScan ? edge : []
    let shown = ([Self.scanRowID] + edge).compactMap { id in sortKey(id).map { (id, $0) } }
    let hidden = Set(reportedGaps.map(\.lowerBound)).subtracting(visibleGaps().keys)
    let update = materializer.applyRead(
      of: .span, page: read.page, context: read.context, reachedEnd: read.reachedEnd, remaining: read.remaining,
      muted: ruling(read.muted), readTo: read.readTo)
    wait(for: read.waiting)
    let exposed =
      mutant == .scanExposedGapsLate
      ? [] : visibleGaps().keys.filter { hidden.contains($0) && indexByID[gapRowID(lowerBound: $0)] == nil }.sorted()
    span.exposedGaps.formUnion(exposed)
    var moved: [TimelineRowID] = []
    for (id, key) in shown where modelsByID[id] != nil {
      if mutant == .scanKeyPinnedAtTopEdge { span.pinned[id] = key }
      guard read.request.end == .older, mutant != .scanOlderLeavesGapRow,
        case .homeGap(let gap) = modelsByID[id]?.content, gapKey(gap) != key
      else { continue }
      span.pinned[id] = key
      moved.append(id)
    }
    span.unread = read.spanUnread
    span.load = .idle
    span.fills.append(
      HomeScanFill(end: read.request.end, edgeGaps: edgeGaps, moved: moved, exposed: exposed, token: span.readToken))
    span.readToken = nil
    noteSpanEdges()
    pending.append(update)
    check(read.muted)
  }

  /// The scan read could not read the store: the row shows why and can be tapped again.
  public func scanFailed(_ reason: String) {
    guard materializer.shape.read(of: .span) != nil else { return }
    materializer.failRead(of: .span)
    span.readToken = nil
    span.load = .failed(reason)
    span.rowChanged = true
  }

  /// The span's counts read again (`spanCountsRequested`). An answer to a request a later one, a change to the span
  /// or a scan read overtook is dropped. A count of 0 merges the stretches; the scan row then leaves like a late
  /// removal (R11).
  public func spanCounted(_ counts: HomeSpanCounts, for request: HomeSpanCountRequest) {
    guard request.number == span.countRequest, materializer.shape.span != nil else { return }
    span.unread = counts.unread
    wait(for: counts.waiting)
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

  /// Asks for the span's counts when a batch touched them, unless a scan read runs (its counts come after its page) or
  /// its posts still wait for their tick (a count of 0 would take the scan row away before they land).
  func requestSpanCounts() {
    guard span.countsStale, span.waiting == nil, materializer.shape.read(of: .span) == nil, let spanCountsRequested,
      let above = materializer.shape.top.lower, let below = materializer.shape.lower?.upper
    else { return }
    span.countsStale = false
    span.countRequest += 1
    spanCountsRequested(
      HomeSpanCountRequest(above: above, below: below, marker: unread.marker, number: span.countRequest))
  }

  /// The unread range's count as read (`rangeCountRequested`); an answer to a request a later change overtook is
  /// dropped.
  public func rangeCounted(_ count: Int, for request: HomeRangeCountRequest) {
    if unread.rangeCounted(count, for: request) { recount() }
  }

  /// Asks for the unread range's count when the range changed or a batch touched it, once per tick.
  func requestRangeCount() {
    guard let rangeCountRequested, unread.rangeCountStale, var request = unread.takeRangeCountRequest() else { return }
    // The store's count leaves out the account and the muted people itself, and reads no text for the other mutes.
    request.leftOut = materializer.leftOut.count { post in
      request.range.contains(post.order) && post.author != account && !mutes.rules.people.contains(post.author)
    }
    rangeCountRequested(request)
  }

  /// Whether a batch may change the unread range's count: a post inside it, or a deletion (its target may be one,
  /// wherever the window has it).
  func touchesRange(_ events: [Event]) -> Bool {
    guard let range = unread.range else { return false }
    return events.contains { event in
      event.kind == 5
        || (event.kind == 1 || event.kind == 6) && range.contains(HomeOrder(createdAt: event.createdAt, id: event.id))
    }
  }

  /// The id of the row gap `lower` shows under (`HomeGap.rowID(lowerBound:generation:)`).
  public func gapRowID(lowerBound lower: Int64) -> TimelineRowID {
    HomeGap.rowID(lowerBound: lower, generation: gapGenerations[lower] ?? 0)
  }

  /// The scan row in this tick's batch: inserted with the first rows; removed when a fill merged the stretches (named
  /// as filled); else updated in place when its count or load changed (its height stays). While a read's posts wait for
  /// the batch that lands them it neither leaves nor changes its count.
  func applyScanRow(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    let shown = modelsByID[Self.scanRowID]
    if span.waiting != nil {
      if let shown, span.rowChanged { updateScanRow(shown, &builder) }
      return
    }
    if materializer.shape.span == nil {
      if work.scanFill != nil, shown != nil { removeRow(Self.scanRowID, &builder) }
      return
    }
    noteSpanEdges()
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
    updateScanRow(shown, &builder)
  }

  /// The shown scan row takes its count and load now, when either changed.
  private func updateScanRow(_ shown: TimelineRowModel, _ builder: inout HomeBatchBuilder) {
    span.rowChanged = false
    let content = scanContent()
    if case .homeScan(let current) = shown.content, current == content { return }
    shown.resolve(.homeScan(content))
    builder.updated.insert(Self.scanRowID)
  }

  /// Whether this tick's batch has scan row work: the row to insert, or its count or load changed.
  var scanRowPending: Bool {
    if span.waiting != nil { return span.rowChanged && modelsByID[Self.scanRowID] != nil }
    guard materializer.shape.span != nil else { return false }
    return modelsByID[Self.scanRowID] == nil || span.rowChanged
  }

  /// Where the scan row sorts: right above the lower stretch's upper read cursor, before the posts of that order; after
  /// the stretches merged, right above where that cursor was, while it waits to leave. Not right below the top
  /// stretch's lower edge, though the row shows there too: a newer-end page moves that edge down past where the page's
  /// posts will land, and a merge moves it to the lower stretch's lower edge, while the row stands where it was; the
  /// next post placed by order would land on the wrong side of it. Nothing stands between the two edges but the gap
  /// rows clipped at the top one, which sort above both.
  var scanKey: HomeRowKey? {
    #if DEBUG
      if mutant == .scanKeyAtTopEdge || mutant == .scanKeyPinnedAtTopEdge {
        let edge = materializer.shape.span == nil ? span.topEdge : materializer.shape.top.lower
        return edge.map { HomeRowKey($0, rank: .scanAfterGaps) }
      }
    #endif
    return (materializer.shape.lower?.upper ?? span.edge).map { HomeRowKey($0, rank: .scan) }
  }

  /// Notes the span's edges while it exists, so the scan row keeps its key once the stretches merged.
  func noteSpanEdges() {
    guard materializer.shape.span != nil else { return }
    span.edge = materializer.shape.lower?.upper
    #if DEBUG
      span.topEdge = materializer.shape.top.lower
    #endif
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
