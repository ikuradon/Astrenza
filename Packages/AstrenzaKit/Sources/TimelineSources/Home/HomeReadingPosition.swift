import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Synchronization

/// The unread range (decision 0002, "Unread badge"): the posts strictly between two posts the reader was shown, older
/// than the read marker, that the reader has not been shown at the top of the list since the marker moved across the
/// span. Passing the scan row reads none of the posts behind it.
public struct HomeUnreadRange: Hashable, Sendable {
  public let upper: HomeOrder
  public let lower: HomeOrder

  /// Nil unless `upper` lists above `lower`: a range whose ends met has ended.
  public init?(upper: HomeOrder, lower: HomeOrder) {
    guard upper < lower else { return nil }
    self.upper = upper
    self.lower = lower
  }

  public func contains(_ order: HomeOrder) -> Bool { upper < order && order < lower }
}

/// The home timeline's reading position as saved per account (decision 0002, UX-2): the post being read and its
/// offset from the ruler (the anchor, rule R6), the read marker, the newest post the user has read (the unread badge
/// counts the posts above it), and the unread range beside it.
public struct HomeSavedPosition: Hashable, Sendable {
  public internal(set) var post: EventID
  /// The post's top minus the ruler, in points.
  public internal(set) var offset: Double
  public internal(set) var marker: HomeOrder?
  public internal(set) var unreadRange: HomeUnreadRange?
  /// A list with posts of its own: the oldest second it showed (`HomeTimelineSource.shownDownTo`).
  public internal(set) var floor: Int64?

  public init(
    post: EventID, offset: Double, marker: HomeOrder? = nil, unreadRange: HomeUnreadRange? = nil, floor: Int64? = nil
  ) {
    self.post = post
    self.offset = offset
    self.marker = marker
    self.unreadRange = unreadRange
    self.floor = floor
  }

  /// The saved anchor's post and offset with the stored read state.
  public init(post: EventID, offset: Double, state: TimelineReadState, floor: Int64? = nil) {
    let order = { (cursor: TimelineCursor) in HomeOrder(createdAt: cursor.createdAt, id: cursor.id) }
    self.init(
      post: post, offset: offset, marker: state.marker.map(order),
      unreadRange: state.unreadRange.flatMap { HomeUnreadRange(upper: order($0.upper), lower: order($0.lower)) },
      floor: floor)
  }

  /// The read state to save in place of `stored`, whole (`ReadStateStore.saveReadState` replaces every part): this
  /// position's marker, else the stored one, and this position's unread range, none removing the stored one.
  public func readState(over stored: TimelineReadState) -> TimelineReadState {
    let cursor = { (order: HomeOrder) in TimelineCursor(createdAt: order.createdAt, id: order.id) }
    var state = stored
    if let marker { state.marker = cursor(marker) }
    state.unreadRange = unreadRange.flatMap { UnreadRange(upper: cursor($0.upper), lower: cursor($0.lower)) }
    return state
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

  /// The unread range a relaunch starts from: the saved one, unless it does not lie below the marker (every post newer
  /// than the marker is unread already, and counting it twice would raise the badge).
  var unreadRange: HomeUnreadRange? {
    guard let range = saved.unreadRange, let marker, !(range.upper < marker) else { return nil }
    return range
  }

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
