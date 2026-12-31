import HomeTimeline
import NostrKit
import TimelineRows

// MARK: Taking updates
extension HomeTimelineSource {
  /// The materialized updates since the last tick, and a profile list's header and end row work.
  func takePending(_ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    takePins()
    for (index, update) in pending.enumerated() {
      take(update, fillsEnd: fillsEnd(update: index), &work, fill: &fill, now: now)
    }
    takeScanFills(pending, fill: &fill)
    pending.removeAll()
    takeProfileWork(&work)
  }

  /// One materialized update into this tick's work: top posts (counted, held during a momentum), late inserts (waiting
  /// under R11, except what a gap load brings: `fill`, or parked for an older end), removals, appends and resolves.
  /// While the end row's load fills an empty profile list, every post it takes is that fill (`beginEndFill()`).
  private func take(
    _ update: HomeUpdate, fillsEnd: Bool, _ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double
  ) {
    for id in update.muted { leave(id, asked: false) }
    // A top post a deletion removed before it showed (held, or released in this tick) is never shown: it no longer
    // counts.
    for id in update.removed { unread.leftUnshown(id) }
    if fillsEnd {
      let ids = update.top + update.late + update.appended
      fill.ids += ids
      if !ids.isEmpty, !fill.gaps.contains(Self.gapRowID) { fill.gaps.append(Self.gapRowID) }
    } else {
      takeInserts(update, &work, fill: &fill, now: now)
    }
    for id in update.removed {
      // A removed post with no row now never gets one (what applies skips it): its removal is done.
      guard indexByID[Self.rowID(id)] != nil else {
        materializer.removalApplied(id)
        continue
      }
      if mutant == .deletionsAtOnce {
        work.removedAtOnce.append(.remove(Self.rowID(id)))
      } else {
        // The account's own deletion is the user's doing: the post they deleted does not stay on screen.
        changes.waitLate(.remove(Self.rowID(id)), request: nil, asked: wroteRow(Self.rowID(id)), time: now)
      }
    }
    work.appendsGap = work.appendsGap || update.appendsGap
    work.resolved.formUnion(update.resolved)
  }

  /// The posts of one update: top posts, late inserts (a gap load's are its fill) and appends.
  private func takeInserts(_ update: HomeUpdate, _ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    let late = belowTopGap(update.top)
    if hasHeader, mutant != .profileTopInserts {
      // Below the header: a boundary between two shown rows.
      for id in update.top { changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now) }
    } else {
      work.top += queueTop(late.isEmpty ? update.top : update.top.filter { !late.contains($0) }, now: now)
    }
    for id in update.late + late {
      if let lower = loadingGap(of: id) {
        takeGapPost(id, of: lower, fill: &fill)
      } else {
        changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now)
      }
    }
    work.appended += update.appended
  }

  /// Counts new top posts as unread; returns them when they apply now, or holds them during a momentum. A post a deletion
  /// already removed (both arrived since the last tick) is never shown and not counted, and one the account wrote is
  /// not counted either.
  private func queueTop(_ ids: [EventID], now: Double) -> [EventID] {
    guard !ids.isEmpty else { return [] }
    unread.arrive(ids.filter { id in materializer.post(id).map { $0.author != account } ?? false })
    if let hold = growthHold, hold.holdsStructure() {
      changes.hold(HomeHeldWork(ids: ids), time: now)
      return []
    }
    return ids
  }

  /// Who joined a row of Mentions, or went from it, shows at once, in the lines the row has. The form that is theirs waits
  /// as every late change does.
  func queueForms(_ work: HomeTickWork, now: Double) {
    for id in work.resolved.sorted() where hasOtherForm(id) {
      let change = HomeLateChange.reshape(Self.rowID(id))
      if !changes.waitingLate.contains(where: { $0.change == change }) {
        changes.waitLate(change, request: nil, time: now)
      }
    }
  }

  /// Whether the people of row `id` take another form than it shows.
  private func hasOtherForm(_ id: EventID) -> Bool {
    guard case .post(let shown) = modelsByID[Self.rowID(id)]?.content, let form = shown.crowd?.isSeveral,
      let now = materializer.post(id)?.crowd?.isSeveral
    else { return false }
    return form != now
  }

  /// Every waiting late insert moves below the shown row now right above where it lands (rows shown since it was
  /// queued may sit between), so R11 judges the boundary it will apply at; one whose post was deleted ends, and so do
  /// a gap row the sync no longer reports, the removal of a post that is no longer muted, and the form of a row or the
  /// height of a quote that has it again.
  func retargetWaitingInserts(now: Double) {
    guard !changes.waitingLate.isEmpty else { return }
    let gaps = visibleGaps()
    changes.reviseWaiting(ending: .dropped, time: now) { change in
      switch change {
      case .insert(let id, _):
        guard let order = materializer.post(id)?.order else { return nil }
        return .insert(id, after: rowAbove(order))
      case .insertGap(let lower, _):
        guard let gap = gaps[lower], let key = gapKey(gap) else { return nil }
        return .insertGap(lower, after: rowAbove(key))
      case .removeGap(let id):
        // A gap the sync reports again stays.
        return HomeGap.lowerBound(of: id).flatMap { gaps[$0] } == nil ? change : nil
      case .reshape(let row):
        return EventID(hex: row.rawValue).map(hasOtherForm) == true ? change : nil
      case .quote(let row):
        return EventID(hex: row.rawValue).map(hasOtherQuote) == true ? change : nil
      case .remove(let row):
        guard let id = EventID(hex: row.rawValue), materializer.post(id) != nil, !materializer.leaves(id) else {
          return change
        }
        return nil
      }
    }
  }

  /// What the hold releases in this tick (`TimelineChangeOwner.releaseHeld`): held growths, gap loads, top inserts.
  func takeReleased(_ work: inout HomeTickWork, now: Double) {
    for item in changes.releaseHeld(growthHold, now: now) {
      if let id = item.work.growth {
        work.resolved.insert(id)
        work.releasedGrowth.append(id)
      } else if !item.work.gaps.isEmpty {
        work.fill += item.work.ids
        for gap in item.work.gaps { work.filled(gap) }
        work.exposedGaps += item.work.exposedGaps
        work.olderGaps += item.work.olderGaps
        work.tokens += item.work.tokens
        guard mutant != .scanHeldFillLosesEnd else { continue }
        if let end = item.work.scanEnd { work.scanFill = end }
        work.movedGaps += item.work.movedGaps
      } else {
        work.top += item.work.ids
      }
    }
  }

  /// The late changes that apply in this tick: those rule R11 releases, and the removals of posts not shown yet.
  func takeLate(_ work: HomeTickWork, now: Double) -> [(change: HomeLateChange, request: Int?)] {
    // A list that follows shows everything new: a post that arrives a little late belongs there as much as the newest.
    if growthHold?.isFollowing == true { changes.showWaitingChanges() }
    return changes.releaseLateChanges(
      now: now, hold: growthHold,
      structurePending: !work.top.isEmpty || !work.fill.isEmpty || changes.holdsStructure
    ) { indexByID[$0] != nil } + work.removedAtOnce.map { ($0, nil) }
  }
}
