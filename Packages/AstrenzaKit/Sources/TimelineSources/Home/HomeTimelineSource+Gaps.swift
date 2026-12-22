import HomeTimeline
import NostrKit
import SyncCore
import TimelineRows

/// Gap rows and their loads (decision 0002, UX-3 "Gap load"):
/// - A gap the sync reports shows as a row at the oldest end of its range (`HomeGapKeys`), so the posts of the range
///   already stored sit above it, when that end lies in a loaded stretch of the window; else at the lower edge of the
///   lowest stretch its range overlaps (`gapPlacement`), and not at all when it overlaps none. It appears and goes away
///   like a late insert and a late removal (R11, held during a momentum). The gaps known when the first page applies
///   apply with it, so a restored position keeps the rows it was saved among.
/// - Tapping it loads the part of its range inside the stretch it shows in, from the end the tap asks for (the
///   half-screen rule, `gapLoadRequested`); the row shows its loading state at the same height. A newer end loads that
///   whole part, and the posts it brings apply at once, held only during a momentum, where their order puts them: above
///   the gap row. An older end loads a slice from the part's oldest end, as long as the row's span
///   (`HomeOlderGapLoad`), and its posts are parked as they arrive and apply in one batch when the load ended, with the
///   row's new state, held during a momentum like the rest. When the load ends, a gap the sync no longer reports leaves
///   at once (the last row of the list shows that its range loaded and leaves once off screen, as does a gap the sync
///   stopped reporting without a load, so no row is a button that does nothing); one with more to load stays below
///   what was loaded, tappable; a failed or stalled load leaves it tappable with a short reason. When the gap's oldest
///   end moved, by the load or without one, the gaps left in the row's range take its place in the same batch (with the
///   load's state): a row shows its range loaded only when no gap the sync reports overlaps it. Without a load that
///   exchange waits while the row is on screen (a silent relay moves the end with every slice of older posts), and a tap
///   loads the range the row names. A row that leaves because the sync lists its authors as unreachable (their relays
///   are all down) says so while it waits, at the same height.
/// - The batches of a load name the gap rows they fill (`TimelineApplyBatch.filledGaps`), an older end's with its end:
///   when one is the row the list keeps in place, the list keeps the nearest row above it that stays for a newer end,
///   below it for an older end.
extension HomeTimelineSource {
  /// The sync's gaps now (its `SyncState.gaps`), and the missing ranges of each author it lists as unreachable (its
  /// `SyncState.unreachableGaps`): the rows follow in the next tick.
  public func showGaps(_ gaps: [ClosedRange<Int64>], unreachable: [[ClosedRange<Int64>]] = []) {
    reportedGaps = gaps
    unreachableGaps = unreachable
  }

  /// A rebuilt timeline takes over the gap loads of the one it replaces (call before its first page applies): a load
  /// running at the rebuild ends on it (`gapLoadEnded`), a failed gap keeps its reason and a row its span. An older
  /// end's parked posts stay behind: the rebuilt list reads what was stored from the store, and parks what arrives
  /// after.
  public func takeGapLoads(from shown: HomeTimelineSource) {
    loadingGaps = shown.loadingGaps
    failedGaps = shown.failedGaps
    finishingGapLoads = shown.finishingGapLoads
    gapEnds = shown.gapEnds.takenOver(keepingTokens: mutant == .tokenSurvivesRebuild)
    if mutant == .tokenSurvivesRebuild { tapTokens.live = shown.tapTokens.live }
  }

  /// The user tapped load row `id`. The scan row loads the next page of the span from `end`; a gap row loads the part
  /// of its range inside the stretch it shows in, unless a load of it runs: all of it from the newer end, or from the
  /// older end the slice of its span from that part's oldest end (`HomeOlderGapLoad`), where the row accepts it
  /// (`acceptsOlderEnd(for:)`; a profile list's gap row loads its newer end whatever the list picked); the end
  /// row tries to load older posts again. The tap is the user's action: a fallback restore holds no more.
  public func loadGap(_ id: TimelineRowID, end: HomeLoadEnd) {
    let token = tapTokens.pending
    tapTokens.pending = nil
    if id == Self.scanRowID { return loadScan(end: end, token: token) }
    releaseHeldPosition()
    if id == Self.gapRowID { return updates == .bounded ? loadOlder() : tapEnd() }
    guard let lower = HomeGap.lowerBound(of: id), loadingGaps[lower] == nil,
      let gap = visibleGaps()[lower] ?? movedGap(id), let loads = gapPlacement(gap.range)?.loads, let gapLoadRequested
    else { return }
    loadingGaps[lower] = loads
    failedGaps[lower] = nil
    guard end == .older, acceptsOlderEnd(for: id) else { return gapLoadRequested(id, loads, .newer) }
    gapLoadRequested(id, loads, gapEnds.begin(lower, over: loads, token: token))
  }

  /// Which end a tap on row `id` may load (decision 0002, "Gap load"): either for the scan row and a gap row of a live
  /// list; the newer end for a profile list's every row.
  public func acceptsOlderEnd(for id: TimelineRowID) -> Bool {
    updates == .live && (id == Self.scanRowID || HomeGap.lowerBound(of: id) != nil)
  }

  /// The load of gap row `id` ended, and what it stored reached this source (`receive`): `failure` is why it failed or
  /// stalled (`nil`: it loaded what it could), `gaps` the sync's gaps after it, `unreachable` the missing ranges of the
  /// authors it lists as unreachable then, and `cut` whether a relay's page budget or time cut it short.
  public func gapLoadEnded(
    _ id: TimelineRowID, failure: String?, gaps: [ClosedRange<Int64>], unreachable: [[ClosedRange<Int64>]] = [],
    cut: Bool = false
  ) {
    guard let lower = HomeGap.lowerBound(of: id), loadingGaps[lower] != nil else { return }
    finishingGapLoads[lower] = failure
    if cut { gapEnds.cut.insert(lower) } else { gapEnds.cut.remove(lower) }
    reportedGaps = gaps
    unreachableGaps = unreachable
  }

  /// The loads that ended since the last tick end in it, after the posts they stored were taken as theirs. A reported
  /// gap that overlaps the range loaded under another lower bound (the load moved the gap's oldest end) carries the
  /// tapped row's state: its failure, its span and its place in the batch that removes that row (`carriedGaps`).
  ///
  /// An older end ends in one batch with its parked posts (`endOlderLoad`), and not during a momentum; the live tap
  /// token's ends alone in the next tick (`applyTokenFill`).
  func finishGapLoads(into fresh: inout HomeHeldWork) {
    for (lower, failure) in finishingGapLoads.sorted(by: { $0.key < $1.key }) where !olderEndWaits(lower) {
      guard !holdsGapFillForItsTick(lower) else { continue }
      finishGapLoad(lower, failure: failure, into: &fresh)
    }
  }

  /// Gap `lower`'s ended load ends now (`finishGapLoads`).
  func finishGapLoad(_ lower: Int64, failure: String?, into fresh: inout HomeHeldWork) {
    finishingGapLoads[lower] = nil
    let loaded = loadingGaps.removeValue(forKey: lower)
    if let failure { failedGaps[lower] = failure }
    endedGapLoads.insert(lower)
    let span = endOlderLoad(lower, failed: failure != nil, into: &fresh)
    guard let loaded else { return }
    for range in reportedGaps where range.lowerBound != lower && range.overlaps(loaded) {
      guard loadingGaps[range.lowerBound] == nil else { continue }
      carriedGaps[range.lowerBound] = gapRowID(lowerBound: lower)
      failedGaps[range.lowerBound] = failure
      if let span { gapEnds.spans[range.lowerBound] = span }
    }
  }

  /// The gap rows to show now, by lower bound: the reported gaps, and the ones loading (a load keeps its row until it
  /// ended), without those that overlap no loaded stretch (`gapPlacement`).
  func visibleGaps() -> [Int64: HomeGap] {
    var gaps: [Int64: HomeGap] = [:]
    for range in reportedGaps {
      let load: HomeGap.Load =
        loadingGaps[range.lowerBound] != nil
        ? .loading
        : failedGaps[range.lowerBound].map {
          .failed($0)
        } ?? .idle
      gaps[range.lowerBound] = HomeGap(range: range, load: load)
    }
    for (lower, range) in loadingGaps where gaps[lower] == nil {
      gaps[lower] = HomeGap(range: range, load: .loading)
    }
    return gaps.filter { gapPlacement($0.value.range) != nil }
  }

  /// The gap of a row still shown though the sync reports what is left of it under another oldest end (`rowsKept`).
  private func movedGap(_ id: TimelineRowID) -> HomeGap? {
    guard case .homeGap(let row) = modelsByID[id]?.content, reportedGaps.contains(where: { $0.overlaps(row.range) })
    else { return nil }
    return row
  }

  /// The shown rows that stay though what is left of their gap is reported under another oldest end, by lower bound:
  /// those on screen. Nobody asked for the exchange, and the posts below the row would jump by its height. A load of the
  /// row that just ended is the user's own, and so is a scan row's fill that lands now.
  private func rowsKept(_ gaps: [Int64: HomeGap], shown: Set<Int64>, scanLands: Bool) -> Set<Int64> {
    guard !scanLands, let hold = growthHold else { return [] }
    return shown.filter { lower in
      let id = gapRowID(lowerBound: lower)
      guard gaps[lower] == nil, !endedGapLoads.contains(lower), case .homeGap(let row) = modelsByID[id]?.content
      else { return false }
      return gaps.values.contains { $0.range.overlaps(row.range) } && hold.isOnScreen(.row(id))
    }
  }

  /// The gap whose running load brought post `id`, by lower bound: its time is in the range asked for (an older end's
  /// slice).
  func loadingGap(of id: EventID) -> Int64? {
    guard let createdAt = materializer.post(id)?.createdAt else { return nil }
    return loadingGaps.keys.sorted().first { lower in
      (gapEnds.loads[lower]?.slice ?? loadingGaps[lower])?.contains(createdAt) ?? false
    }
  }

  /// The posts gap loads brought in this tick apply now, naming the gap rows they fill (an older end's with its end),
  /// or wait during a momentum (released with the top inserts).
  func queueFill(_ fresh: HomeHeldWork, _ work: inout HomeTickWork, now: Double) {
    guard !fresh.ids.isEmpty || fresh.scanEnd != nil || !fresh.olderGaps.isEmpty else { return }
    if let hold = growthHold, hold.holdsStructure() {
      changes.hold(fresh, time: now)
      return
    }
    work.fill += fresh.ids
    for gap in fresh.gaps { work.filled(gap) }
    if let end = fresh.scanEnd { work.scanFill = end }
    work.movedGaps += fresh.movedGaps
    work.exposedGaps += fresh.exposedGaps
    work.olderGaps += fresh.olderGaps
    work.tokens += fresh.tokens
  }

  /// Gap rows to add, remove or change: a new gap waits under R11 like a late insert; a gap gone waits like a late
  /// removal, unless its load just ended (it leaves at once, with the load's posts, outside a momentum). The last row
  /// of the list leaves like a late removal even then, showing that its range loaded: leaving on screen would shorten
  /// the list under the reader. A gap gone whose range a reported gap still overlaps is replaced by it in one batch
  /// (`carryMovedGaps`). A shown gap row whose range or load changed is updated in place (its height stays).
  func queueGapRows(_ work: inout HomeTickWork, now: Double) {
    let gaps = visibleGaps()
    let shown = Set(rows.lazy.compactMap { HomeGap.lowerBound(of: $0.id) })
    let holds = growthHold?.holdsStructure() ?? false
    // Before any gap takes a shown row's place: one that lands with a waiting fill does not take it in this batch.
    let scanLands = work.filledGaps.contains(Self.scanRowID)
    let reserved = reserveGapsForWaitingFills(scanLands: scanLands, now: now)
    let unreserved = gaps.filter { !reserved.contains($0.key) }
    let kept = rowsKept(unreserved, shown: shown, scanLands: scanLands)
    carryMovedGaps(unreserved, shown: shown.subtracting(kept))
    let carried = carryGaps(unreserved, shown: shown, holds: holds, &work, now: now)
    let (waiting, removing) = waitingGapChanges()
    for lower in gaps.keys.sorted()
    where !shown.contains(lower) && !waiting.contains(lower) && !carried.contains(lower)
      && !span.exposedGaps.contains(lower) && !reserved.contains(lower)
    {
      guard let gap = gaps[lower] else { continue }
      queueNew(gap, &work, now: now)
    }
    for lower in shown.sorted() {
      let id = gapRowID(lowerBound: lower)
      guard let gap = gaps[lower] else {
        // A row one of those gaps replaces leaves with it (`queueReplacedGapRows`).
        guard !isReplaced(id, by: reserved, gaps) else { continue }
        if kept.contains(lower) {
          keepMovedRow(id, waiting: removing.contains(id), &work, now: now)
          continue
        }
        queueGone(id, gaps: gaps, waiting: removing.contains(id), &work, now: now)
        continue
      }
      if case .homeGap(let current) = modelsByID[id]?.content, current != gap { work.gapUpdates.append(gap) }
    }
    if !holds { endedGapLoads = [] }
  }

  /// The gap rows waiting as late inserts (by lower bound) and as late removals.
  func waitingGapChanges() -> (inserts: Set<Int64>, removals: Set<TimelineRowID>) {
    var inserts = Set<Int64>()
    var removals = Set<TimelineRowID>()
    for change in changes.waitingLate {
      if case .insertGap(let lower, _) = change.change { inserts.insert(lower) }
      if case .removeGap(let id) = change.change { removals.insert(id) }
    }
    return (inserts, removals)
  }

  /// A gap not shown yet: into an empty list at once, else waiting under R11 below the row above its place.
  private func queueNew(_ gap: HomeGap, _ work: inout HomeTickWork, now: Double) {
    let lower = gap.range.lowerBound
    if rows.isEmpty {
      work.gapInserts.append(lower)
    } else if let key = gapKey(gap) {
      changes.waitLate(.insertGap(lower, after: rowAbove(key)), request: nil, time: now)
    }
  }

  /// A shown row whose gap the sync no longer reports, while gaps it reports overlap the row's range (one relay's
  /// resume closed its part, another's did not): those gaps take the row's place (`carriedGaps`), as after a load, but not
  /// for a row that stays (`rowsKept`).
  private func carryMovedGaps(_ gaps: [Int64: HomeGap], shown: Set<Int64>) {
    for lower in shown.sorted() where gaps[lower] == nil {
      let id = gapRowID(lowerBound: lower)
      guard case .homeGap(let row) = modelsByID[id]?.content else { continue }
      for gap in gaps.values where !shown.contains(gap.range.lowerBound) && gap.range.overlaps(row.range) {
        guard loadingGaps[gap.range.lowerBound] == nil, carriedGaps[gap.range.lowerBound] == nil else { continue }
        carriedGaps[gap.range.lowerBound] = id
      }
    }
  }

  /// The reported gaps that carry a tapped row's state (`carriedGaps`) and are not shown: they apply in this batch,
  /// where the tapped row leaves (one waiting as a late insert stops waiting), or all wait with it during a momentum.
  /// Returns the lower bounds handled here.
  private func carryGaps(
    _ gaps: [Int64: HomeGap], shown: Set<Int64>, holds: Bool, _ work: inout HomeTickWork, now: Double
  ) -> Set<Int64> {
    guard !carriedGaps.isEmpty else { return [] }
    let carried = Set(carriedGaps.keys.filter { gaps[$0] != nil && !shown.contains($0) })
    if holds { return carried }
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      if case .insertGap(let lower, _) = change, carried.contains(lower) { return nil }
      return change
    }
    work.carriedInserts = carried.sorted()
    carriedGaps = [:]
    return carried
  }

  /// Shown gap row `id`, whose gap is gone: it leaves at once (outside a momentum: the next tick tries again) when a
  /// gap left in its range takes its place, or when its load just ended and it is not the last row; else it waits like
  /// a late removal and shows, disabled and at the same height, its range loaded, or that the posts of the authors the
  /// sync now lists as unreachable can't be loaded (a gap a resume closed while on screen is no button that does
  /// nothing, and one whose authors' relays went down does not claim it loaded).
  func queueGone(
    _ id: TimelineRowID, gaps: [Int64: HomeGap], waiting: Bool, _ work: inout HomeTickWork, now: Double
  ) {
    guard case .homeGap(let current) = modelsByID[id]?.content else {
      if !waiting { changes.waitLate(.removeGap(id), request: nil, time: now) }
      return
    }
    let replaced = gaps.values.contains { $0.range.overlaps(current.range) }
    if replaced || (endedGapLoads.contains(current.range.lowerBound) && !isLastRow(id)) {
      guard !(growthHold?.holdsStructure() ?? false) else { return }
      work.gapRemovals.append(id)
      work.filled(id)
      return
    }
    let people = unreachableGaps.filter { $0.contains { $0.overlaps(current.range) } }.count
    let load: HomeGap.Load = people > 0 ? .unreachable(people) : .loaded
    if current.load != load { work.gapUpdates.append(HomeGap(range: current.range, load: load)) }
    if !waiting { changes.waitLate(.removeGap(id), request: nil, time: now) }
  }

  /// A row that stays (`rowsKept`) waits like a late removal. Posts are still missing in its range, so it stays a button
  /// (`movedGap`).
  private func keepMovedRow(_ id: TimelineRowID, waiting: Bool, _ work: inout HomeTickWork, now: Double) {
    guard case .homeGap(let row) = modelsByID[id]?.content else { return }
    let load = failedGaps[row.range.lowerBound].map { HomeGap.Load.failed($0) } ?? .idle
    if row.load != load { work.gapUpdates.append(HomeGap(range: row.range, load: load)) }
    if !waiting { changes.waitLate(.removeGap(id), request: nil, time: now) }
  }

  /// Tells `gapsOnScreenChanged` the ranges of the gap rows on screen when they changed (decision 0002, "Backfill after
  /// an absence"): inside the list's bounds, as R11 judges a late change's position, read after the tick's batch, during
  /// a momentum too. A row that comes on screen while the backfill loads it shows what the load brings like a late
  /// insert, so a report one tick late moves nothing. Only a live list tells it: the backfill is its live stream's.
  func tellGapsOnScreen() {
    guard let gapsOnScreenChanged else { return }
    var ranges: [ClosedRange<Int64>] = []
    if let hold = growthHold, updates == .live, mutant != .gapsNeverOnScreen {
      for range in reportedGaps {
        let id = gapRowID(lowerBound: range.lowerBound)
        guard indexByID[id] != nil, hold.isOnScreen(.row(id)) else { continue }
        ranges.append(range)
      }
    }
    guard ranges != toldGapsOnScreen else { return }
    toldGapsOnScreen = ranges
    gapsOnScreenChanged(ranges)
  }

  /// The gap rows of the first rows, and those that take a tapped row's place: they apply in this batch, in their
  /// order.
  func insertFirstGapRows(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    let gaps = visibleGaps()
    for lower in work.gapInserts + work.carriedInserts {
      guard let gap = gaps[lower], let key = gapKey(gap) else { continue }
      insertGapRow(gap, at: landingIndex(key, from: 0), &builder)
    }
  }

  /// No post or gap row follows row `id` (at most the row that closes the window).
  private func isLastRow(_ id: TimelineRowID) -> Bool {
    guard let index = indexByID[id] else { return false }
    return rows[(index + 1)...].allSatisfy { $0.id == Self.gapRowID }
  }

  /// This tick's gap row removals and updates.
  func applyGapRows(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    for id in work.gapRemovals { removeRow(id, &builder) }
    for gap in work.gapUpdates {
      let id = gapRowID(lowerBound: gap.range.lowerBound)
      guard let model = modelsByID[id] else { continue }
      model.resolve(.homeGap(gap))
      builder.updated.insert(id)
    }
  }
}

/// Where a gap row sorts among posts (`HomeOrder`, newest first): right after every post of its oldest second, so the
/// posts of its range sit above it and older ones below.
enum HomeGapKeys {
  static let lastID: EventID = {
    guard let id = EventID(hex: String(repeating: "f", count: 64)) else { preconditionFailure("the last event id") }
    return id
  }()

  static func key(_ lowerBound: Int64) -> HomeOrder {
    HomeOrder(createdAt: lowerBound, id: lastID)
  }
}

/// What one tick of the home source applies.
struct HomeTickWork {
  var top: [EventID] = []
  /// Posts gap loads and scan reads brought, and the load rows they fill (or whose loads ended), in order.
  var fill: [EventID] = []
  /// A scan read's fill applies in this tick, from this end.
  var scanFill: HomeLoadEnd?
  /// The gap rows the scan fill moves among its posts, those taken out before its posts were placed
  /// (`settleScanFill`), and the ids they left and came back under (`moveGapRows`).
  var movedGaps: [TimelineRowID] = []
  var movingGaps: [(TimelineRowID, HomeGap)] = []
  var movedGapIDs: [TimelineRowID] = []
  /// The gaps whose rows the scan fill's page makes show, by lower bound, and the rows inserted for them
  /// (`insertExposedGaps`).
  var exposedGaps: [Int64] = []
  var exposedGapIDs: [TimelineRowID] = []
  /// The gap rows whose older-end loads this tick applies (named as filled from the older end).
  var olderGaps: [TimelineRowID] = []
  /// The tap tokens of the older-end loads this tick applies.
  var tokens: [Int] = []
  private(set) var filledGaps: [TimelineRowID] = []
  /// The first gap row filled (the `fillBelowGap` mutant's).
  var filledGap: TimelineRowID? { filledGaps.first }

  mutating func filled(_ gap: TimelineRowID) {
    if !filledGaps.contains(gap) { filledGaps.append(gap) }
  }
  var appended: [EventID] = []
  var appendsGap = false
  var resolved = Set<EventID>()
  /// The posts whose held growth the hold released in this tick.
  var releasedGrowth: [EventID] = []
  var removedAtOnce: [HomeLateChange] = []
  /// A profile list: the header and the end row apply (the first tick), changed, and the bio opens or closes.
  var profileInsert = false
  var headerChanged = false
  var endChanged = false
  var bioChange: ProfileBioChange?
  /// Gap rows that apply with the first rows (nothing was shown yet), by lower bound.
  var gapInserts: [Int64] = []
  /// Gap rows whose load ended and whose gap the sync no longer reports.
  var gapRemovals: [TimelineRowID] = []
  /// Gap rows that take the place of a tapped row whose load moved the gap's oldest end, by lower bound.
  var carriedInserts: [Int64] = []
  /// Shown gap rows whose range or load changed.
  var gapUpdates: [HomeGap] = []

  var isEmpty: Bool {
    top.isEmpty && fill.isEmpty && scanFill == nil && appended.isEmpty && !appendsGap && resolved.isEmpty
      && removedAtOnce.isEmpty
      && gapInserts.isEmpty && gapRemovals.isEmpty && gapUpdates.isEmpty && carriedInserts.isEmpty
      && !profileInsert && !headerChanged && !endChanged && bioChange == nil
  }
}
