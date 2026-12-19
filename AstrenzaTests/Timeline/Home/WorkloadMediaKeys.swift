import CoreGraphics
import HomeTimeline
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The media layouts (`HomeMediaLayout`) a workload's rows showed and their frames' heights, batch by batch: which
/// declared height changes were a media box's growth (a single picture without `imeta dim` that learned a size which
/// changes its frame's height), not a link card's, and which changed only a box's width (a picture at most the cap's
/// aspect keeps the cap height): declared too, but no growth.
struct WorkloadMediaKeys {
  struct Shown {
    let key: HomeMediaLayout
    let height: CGFloat
  }

  /// The media rows a batch changed.
  struct Changes {
    /// Declared, the media key changed and the frame's height with it.
    var grown: Set<TimelineRowID> = []
    /// Declared, the media key changed, the frame's height did not.
    var widthOnly: Set<TimelineRowID> = []
  }

  private var shown: [TimelineRowID: Shown] = [:]

  static func shown(_ post: HomePost) -> Shown? {
    guard let key = HomeTimelineSource.layout(of: post).media, let height = HomeMediaGeometry.columnHeight(of: post)
    else { return nil }
    return Shown(key: key, height: height)
  }

  /// The rows whose height change `batch` declared and whose media layout it changed, by whether the frame's height
  /// changed; then keeps the layouts of the rows it inserted or updated. `post` reads a row's post after the batch.
  mutating func changed(in batch: TimelineApplyBatch, post: (TimelineRowID) -> HomePost?) -> Changes {
    var changes = Changes()
    for id in batch.heightChanges.keys {
      guard let old = shown[id], let new = post(id).flatMap(Self.shown), new.key != old.key else { continue }
      if new.height != old.height {
        changes.grown.insert(id)
      } else {
        changes.widthOnly.insert(id)
      }
    }
    for id in batch.insertedIDs + Array(batch.updatedIDs) {
      shown[id] = post(id).flatMap(Self.shown)
    }
    for id in batch.removedIDs { shown[id] = nil }
    return changes
  }
}
