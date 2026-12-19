import HomeTimeline
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The repost layouts (`HomeRepostLayout`) a workload's rows showed, batch by batch: which declared height changes
/// changed what a repost draws below its strip (its target arriving in place of the placeholder, going back to it, or
/// the drawn target's own layout changing).
struct WorkloadRepostKeys {
  private var shown: [TimelineRowID: HomeRepostLayout] = [:]

  static func shown(_ post: HomePost) -> HomeRepostLayout? { HomeTimelineSource.layout(of: post).repost }

  /// The rows whose height change `batch` declared and whose repost layout it changed; then keeps the layouts of the
  /// rows it inserted or updated. `post` reads a row's post after the batch.
  mutating func changed(in batch: TimelineApplyBatch, post: (TimelineRowID) -> HomePost?) -> Set<TimelineRowID> {
    var changed: Set<TimelineRowID> = []
    for id in batch.heightChanges.keys {
      guard let old = shown[id], let new = post(id).flatMap(Self.shown), new != old else { continue }
      changed.insert(id)
    }
    for id in batch.insertedIDs + Array(batch.updatedIDs) {
      shown[id] = post(id).flatMap(Self.shown)
    }
    for id in batch.removedIDs { shown[id] = nil }
    return changed
  }
}
