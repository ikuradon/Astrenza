import HomeTimeline
import NostrKit

// What an open list has of the store: a clean-up (docs/spec.md, "Storage") leaves it there. A list reads the store again
// while it is open, and a post gone from it would move the one being read.
extension HomeTimelineSource {
  /// The oldest second the list reaches: of the posts it has, or how far down it reads the store.
  public var reachesDownTo: Int64? { [materializer.oldestRead?.createdAt, end?.floor].compactMap(\.self).min() }

  /// Its posts, and those shown in them.
  public var heldPosts: [EventID] { materializer.heldNotes }
}

extension PostRowsSource {
  /// Its posts, and those shown in them.
  public var heldPosts: [EventID] { materializer.heldNotes }
}
