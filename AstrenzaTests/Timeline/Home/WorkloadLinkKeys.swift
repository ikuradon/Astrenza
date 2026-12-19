import HomeTimeline
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The link card layouts (`HomeLinkCardLayout`) a workload's rows showed, batch by batch: which declared height changes
/// changed a post's link card (its page's preview, then its picture's aspect). A link card's growth is read from the
/// card itself, never from what the media boxes' and the reposts' growths leave over: a release measures a row whose
/// layout came back, and a box can change only its width, both declared and neither a link card's.
struct WorkloadLinkKeys {
  private var shown: [TimelineRowID: HomeLinkCardLayout] = [:]

  static func shown(_ post: HomePost) -> HomeLinkCardLayout? { HomeTimelineSource.layout(of: post).link }

  /// The rows whose height change `batch` declared and whose link card it changed; then keeps the link cards of the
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
