import Foundation
import HomeTimeline
import NostrKit
import Synchronization

/// The home timeline's reading position as saved per account (decision 0002, UX-2): the post being read and its
/// offset from the ruler (the anchor, rule R6), and the read marker, the newest post the user has read (the unread
/// badge counts the posts above it).
public struct HomeSavedPosition: Hashable, Sendable {
  public internal(set) var post: EventID
  /// The post's top minus the ruler, in points.
  public internal(set) var offset: Double
  public internal(set) var marker: HomeOrder?

  public init(post: EventID, offset: Double, marker: HomeOrder? = nil) {
    self.post = post
    self.offset = offset
    self.marker = marker
  }
}

/// A saved position to restore, with the order of its post when the store still holds that post.
public struct HomeRestore: Hashable, Sendable {
  var saved: HomeSavedPosition
  public internal(set) var order: HomeOrder?
  /// A rebuild in place (decision 0002, "Launch from the stored discovery snapshot"): when the saved post is not
  /// shown, the post taking its place keeps its saved offset (the removed-anchor rule), so the list does not move
  /// under the reader. A relaunch puts that post's top at the ruler.
  public var keepsOffset = false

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
public protocol HomePositionStore: Sendable {
  func homePosition() throws -> HomeSavedPosition?
  func saveHomePosition(_ position: HomeSavedPosition) throws
}

/// A position kept in memory (the fixture backend and tests).
public final class MemoryHomePosition: HomePositionStore {
  private let position = Mutex<HomeSavedPosition?>(nil)

  public init(_ initial: HomeSavedPosition? = nil) {
    position.withLock { $0 = initial }
  }

  public func homePosition() throws -> HomeSavedPosition? { position.withLock { $0 } }

  public func saveHomePosition(_ new: HomeSavedPosition) throws {
    position.withLock { $0 = new }
  }
}
