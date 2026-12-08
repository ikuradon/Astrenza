import TimelineSpikeKit

extension TimelineRowModel {
  /// The row of a synthetic event: a gap event becomes a gap row.
  convenience init(synthetic event: SyntheticEvent, state: RowResolveState = RowResolveState()) {
    self.init(id: event.id, content: event.kind == .gap ? .gap : .synthetic(event), state: state)
  }
}

/// A change the harness or the user requests. Queued and applied in the next coalesced batch.
enum TimelineMutation: Hashable, Sendable {
  /// Insert `count` new events at the top (at-top policy: keep the anchor, count them in the pill).
  case insertAtTop(count: Int)
  /// Replace the gap row with `count` events.
  case loadGap(TimelineRowID, count: Int)
  /// User-started "show more" or content-warning reveal.
  case expand(TimelineRowID)
  /// The user muted an author: their rows dim in place, heights unchanged.
  case muteAuthor(authorID: Int)
  /// Scenario-injected unclamped growth.
  case growth(TimelineRowID, points: Double)
  /// A late insert (decision 0002, R11): `count` posts arriving right below `after` (a multi-relay merge, a
  /// backfill overlapping the list), or above the first row when `after` is `nil` (a late insert whose row was
  /// removed while it waited, with no row above). Waits while that position is on screen
  /// (`TimelineStore+LateChanges`).
  case insertLate(after: TimelineRowID?, count: Int)
  /// A late removal (R11): a deletion or a late mute verdict on a post in the list. Waits while the row is on
  /// screen.
  case removeLate(TimelineRowID)

  /// Where a late insert or removal lands (`nil` for every other mutation).
  var latePosition: TimelineLatePosition? {
    switch self {
    case .insertLate(let after, _): after.map { .below($0) } ?? .top
    case .removeLate(let id): .row(id)
    case .insertAtTop, .loadGap, .expand, .muteAuthor, .growth: nil
    }
  }
}

/// The position of a late insert or removal (R11), which the list judges on or off screen.
enum TimelineLatePosition: Hashable, Sendable {
  /// The boundary right below a row (a late insert).
  case below(TimelineRowID)
  /// A row (a late removal).
  case row(TimelineRowID)
  /// The boundary above the first row (a late insert retargeted there).
  case top

  /// The row the position depends on (`nil` for the top, which always exists).
  var rowID: TimelineRowID? {
    switch self {
    case .below(let id), .row(let id): id
    case .top: nil
    }
  }
}
