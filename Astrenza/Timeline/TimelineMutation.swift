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
}
