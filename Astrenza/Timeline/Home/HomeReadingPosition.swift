import CoreGraphics
import HomeTimeline
import NostrKit
import Store
import Synchronization

/// The home timeline's reading position as saved per account (decision 0002, UX-2): the post being read and its
/// offset from the ruler (the anchor, rule R6), and the read marker, the newest post the user has read (the unread
/// badge counts the posts above it).
struct HomeSavedPosition: Hashable, Sendable {
  var post: EventID
  /// The post's top minus the ruler, in points.
  var offset: Double
  var marker: HomeOrder?
}

/// A saved position to restore, with the order of its post when the store still holds that post.
struct HomeRestore: Hashable, Sendable {
  var saved: HomeSavedPosition
  var order: HomeOrder?
  /// A rebuild in place (decision 0002, "Launch from the stored discovery snapshot"): when the saved post is not
  /// shown, the post taking its place keeps its saved offset (the removed-anchor rule), so the list does not move
  /// under the reader. A relaunch puts that post's top at the ruler.
  var keepsOffset = false

  /// The offset of a post restored in place of the saved one.
  var replacementOffset: CGFloat { keepsOffset ? CGFloat(saved.offset) : 0 }

  /// Where the restore reads down to: the saved post, else the newest post read.
  var through: HomeOrder? { order ?? saved.marker }

  /// The read marker a relaunch starts from: the saved one, else the saved post.
  var marker: HomeOrder? { saved.marker ?? order }

  /// The post to restore and its offset, once the first page applied: the saved post at its saved offset. When it is
  /// not shown (a deletion removed it, the store no longer holds it, or it lies past the rows read), the nearest post
  /// shown older than it (or, when the store no longer holds it, older than the newest post read) with its top at the
  /// ruler (at the saved offset for a rebuild, `keepsOffset`); with no older post shown, the oldest post shown. `nil` on an empty timeline, or when neither the saved post
  /// nor a read marker gives a time. `offByOne`: the `restoreOffByOne` mutant (the post below the saved one).
  func anchor(in materializer: HomeMaterializer, offByOne: Bool = false) -> TimelineAnchor? {
    if let post = materializer.post(saved.post) {
      let below = offByOne ? materializer.order.first { post.order < $0 } : nil
      return TimelineAnchor(rowID: HomeTimelineSource.rowID(below?.id ?? post.id), offset: CGFloat(saved.offset))
    }
    guard let through, let post = materializer.order.first(where: { through < $0 }) ?? materializer.order.last else {
      return nil
    }
    return TimelineAnchor(rowID: HomeTimelineSource.rowID(post.id), offset: replacementOffset)
  }
}

/// Where the reading position is kept between launches.
protocol HomePositionStore: Sendable {
  func homePosition() throws -> HomeSavedPosition?
  func saveHomePosition(_ position: HomeSavedPosition) throws
}

/// The position in the account's store: the anchor in `timeline_anchor` and the read marker in `read_marker`, rows of
/// the timeline named "home" (schema v1: no migration).
struct StoredHomePosition: HomePositionStore {
  static let timeline = "home"
  let store: GRDBStore
  let account: PublicKey

  func homePosition() throws -> HomeSavedPosition? {
    guard let anchor = try store.anchor(account: account, timeline: Self.timeline) else { return nil }
    let marker = try store.readMarker(account: account, timeline: Self.timeline)
    return HomeSavedPosition(
      post: anchor.eventID, offset: anchor.offset,
      marker: marker.map { HomeOrder(createdAt: $0.createdAt, id: $0.eventID) })
  }

  func saveHomePosition(_ position: HomeSavedPosition) throws {
    try store.saveAnchor(
      Store.TimelineAnchor(eventID: position.post, offset: position.offset), account: account,
      timeline: Self.timeline)
    if let marker = position.marker {
      try store.saveReadMarker(
        ReadMarker(eventID: marker.id, createdAt: marker.createdAt), account: account, timeline: Self.timeline)
    }
  }
}

/// A position kept in memory (the fixture backend and tests).
final class MemoryHomePosition: HomePositionStore {
  private let position = Mutex<HomeSavedPosition?>(nil)

  init(_ initial: HomeSavedPosition? = nil) {
    position.withLock { $0 = initial }
  }

  func homePosition() throws -> HomeSavedPosition? { position.withLock { $0 } }

  func saveHomePosition(_ new: HomeSavedPosition) throws {
    position.withLock { $0 = new }
  }
}
