import HomeTimeline
import NostrKit
import TimelineRows

// MARK: Taking updates
extension HomeTimelineSource {
  /// The materialized updates since the last tick, and a profile list's header and end row work.
  func takePending(_ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    for (index, update) in pending.enumerated() {
      take(update, fillsEnd: fillsEnd(update: index), &work, fill: &fill, now: now)
    }
    takeScanFills(pending, fill: &fill)
    pending.removeAll()
    takeProfileWork(&work)
  }

  /// One materialized update into this tick's work: top posts (counted, held during a momentum), late inserts (waiting
  /// under R11, except what a gap load brings: `fill`), removals, appends and resolves. While the end row's load fills
  /// an empty profile list, every post it takes is that fill (`beginEndFill()`).
  private func take(
    _ update: HomeUpdate, fillsEnd: Bool, _ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double
  ) {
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
        changes.waitLate(.remove(Self.rowID(id)), request: nil, time: now)
      }
    }
    work.appendsGap = work.appendsGap || update.appendsGap
    work.resolved.formUnion(update.resolved)
  }

  /// The posts of one update: top posts, late inserts (a gap load's are its fill) and appends.
  private func takeInserts(_ update: HomeUpdate, _ work: inout HomeTickWork, fill: inout HomeHeldWork, now: Double) {
    if updates == .bounded, mutant != .profileTopInserts {
      // Below the header: a boundary between two shown rows.
      for id in update.top { changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now) }
    } else {
      work.top += queueTop(update.top, now: now)
    }
    for id in update.late {
      if let gap = loadingGap(of: id) {
        fill.ids.append(id)
        if !fill.gaps.contains(gap) { fill.gaps.append(gap) }
      } else {
        changes.waitLate(.insert(id, after: rowAbove(id)), request: nil, time: now)
      }
    }
    work.appended += update.appended
  }

  /// Counts new top posts (unread, and new in "N new"); returns them when they apply now, or holds them during a
  /// momentum. A post a deletion already removed (both arrived since the last tick) is never shown and not counted.
  private func queueTop(_ ids: [EventID], now: Double) -> [EventID] {
    guard !ids.isEmpty else { return [] }
    unread.arrive(ids.filter { materializer.post($0) != nil })
    if let hold = growthHold, hold.holdsStructure() {
      changes.hold(HomeHeldWork(ids: ids), time: now)
      return []
    }
    return ids
  }

  /// Every waiting late insert moves below the shown row now right above where it lands (rows shown since it was
  /// queued may sit between), so R11 judges the boundary it will apply at; one whose post was deleted ends, and so does
  /// a gap row the sync no longer reports.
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
      case .remove:
        return change
      }
    }
  }
}
