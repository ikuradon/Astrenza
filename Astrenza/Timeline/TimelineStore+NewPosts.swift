import TimelineSources
import TimelineSpikeKit

/// Lookups and conveniences over the store's own state.
extension TimelineStore {
  /// The row's post grows when expanded: long text or a content warning.
  func isExpandable(_ id: TimelineRowID) -> Bool {
    event(id).map { $0.body.isLong || $0.contentWarning != nil } ?? false
  }

  var gapID: TimelineRowID? {
    rows.first { event($0.id)?.kind == .gap }?.id
  }

  func enqueue(_ mutation: TimelineMutation) {
    enqueue(mutation, request: nil)
  }
}
