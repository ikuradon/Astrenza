import HomeTimeline
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// One part of the row layouts (`HomeRowLayout`) a workload's rows showed, batch by batch: which declared height
/// changes changed it. A repost's (its target arriving in place of the placeholder, going back to it, or the drawn
/// target's own layout changing), or a quote card's (its note arriving in place of the small card, going back to it,
/// revealed, or its media's layout changing).
struct WorkloadLayoutKeys<Key: Equatable> {
  private let key: (HomeRowLayout) -> Key?
  private var shown: [TimelineRowID: Key] = [:]

  init(_ key: @escaping (HomeRowLayout) -> Key?) {
    self.key = key
  }

  func shown(_ post: HomePost) -> Key? { key(HomeTimelineSource.layout(of: post)) }

  /// The rows whose height change `batch` declared and whose part it changed; then keeps the parts of the rows it
  /// inserted or updated. `post` reads a row's post after the batch.
  mutating func changed(in batch: TimelineApplyBatch, post: (TimelineRowID) -> HomePost?) -> Set<TimelineRowID> {
    var changed: Set<TimelineRowID> = []
    for id in batch.heightChanges.keys {
      guard let old = shown[id], let new = post(id).flatMap(shown), new != old else { continue }
      changed.insert(id)
    }
    for id in batch.insertedIDs + Array(batch.updatedIDs) {
      shown[id] = post(id).flatMap(shown)
    }
    for id in batch.removedIDs { shown[id] = nil }
    return changed
  }
}

extension WorkloadLayoutKeys<HomeRepostLayout> {
  /// What a repost draws below its strip.
  static var reposts: Self { Self(\.repost) }
}

extension WorkloadLayoutKeys<HomeQuoteLayout> {
  /// What a note's own quote card draws (a repost's target's is the repost's).
  static var quotes: Self { Self(\.quote) }
}
