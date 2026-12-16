import HomeTimeline
import TimelineRows

@testable import TimelineSources

/// The media layouts (`HomeMediaLayout`) a workload's rows showed, batch by batch: which declared height changes were a
/// media box's (a single picture without `imeta dim` that learned its size), not a link card's.
struct WorkloadMediaKeys {
  private var keys: [TimelineRowID: HomeMediaLayout] = [:]

  /// The rows whose height change `batch` declared and whose media layout it changed; then keeps the layouts of the
  /// rows it inserted or updated. `post` reads a row's post after the batch.
  mutating func changed(in batch: TimelineApplyBatch, post: (TimelineRowID) -> HomePost?) -> Set<TimelineRowID> {
    var changed = Set<TimelineRowID>()
    for id in batch.heightChanges.keys {
      guard let old = keys[id], let shown = post(id) else { continue }
      if HomeTimelineSource.layout(of: shown).media != old { changed.insert(id) }
    }
    for id in batch.insertedIDs + Array(batch.updatedIDs) {
      keys[id] = post(id).flatMap { HomeTimelineSource.layout(of: $0).media }
    }
    for id in batch.removedIDs { keys[id] = nil }
    return changed
  }
}
