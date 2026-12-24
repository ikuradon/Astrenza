import HomeTimeline
import NostrKit

/// What Home opens with (decision 0005, section 6): the window read around the saved post (`HomeWindowRead`), and of
/// the stored posts between its two pages those newer than the read marker.
public struct HomeStoreWindow: Sendable {
  public var read: HomeWindowRead
  /// The span's stored posts newer than the read marker that the account did not write, counted after the pages (capped
  /// like `read.spanTotal`).
  public var spanUnread: Int
  /// The second of the post it was read around: the saved one, else the newest, never later than the read (`nil`: the
  /// store holds none). The end of the list goes on from there (`HomeTimelineSource+End.swift`).
  public let place: Int64?
  /// The oldest second the list shows at first.
  let floor: Int64?
  /// A list with a condition: the reposts it cannot judge yet.
  var waiting: [HomeWaitingRepost] = []

  /// `limit`: the oldest second a list with posts of its own may show; it opens there when everything stored is older.
  public init(read: HomeWindowRead, spanUnread: Int = 0, place: Int64? = nil, limit: Int64? = nil) {
    self.read = read
    self.spanUnread = spanUnread
    let place = limit.map { max(place ?? $0, $0) } ?? place
    self.place = place
    floor = place.map { HomeStoreReads.floor(below: $0, limit: limit) }
  }

  /// Every post read, newest first, the newest page first.
  public var posts: [Event] { read.newest + read.around }
}

/// A tap on the scan row asks for a page of the span from one end: between the top stretch's lower read cursor
/// (`above`) and the lower stretch's upper one (`below`), with the read marker for the unread count.
public struct HomeScanRequest: Hashable, Sendable {
  public let end: HomeLoadEnd
  public let above: HomeOrder
  public let below: HomeOrder
  public let marker: HomeOrder?

  public init(end: HomeLoadEnd, above: HomeOrder, below: HomeOrder, marker: HomeOrder?) {
    self.end = end
    self.above = above
    self.below = below
    self.marker = marker
  }
}

/// What a scan row's read brought: the page from its end (newest first, cut at the span's far edge), its context, and
/// the span's counts read again after the page between the edges it leaves.
public struct HomeScanRead: Sendable {
  public let request: HomeScanRequest
  public var page: [Event]
  public var context: [Event] = []
  /// The page reached the span's far edge.
  public var reachedEnd: Bool
  /// The span's stored posts left after the page (0: the stretches merge), and of them those newer than the marker.
  public var remaining = 0
  public var spanUnread = 0
  /// The muted ones among the page and its context.
  public var muted = HomeMuteVerdict.none
  /// A list with a condition: the last post read, shown or not, and the reposts it cannot judge yet.
  var readTo: HomeOrder?
  var waiting: [HomeWaitingRepost] = []

  public init(request: HomeScanRequest, page: [Event], reachedEnd: Bool) {
    self.request = request
    self.page = page
    self.reachedEnd = reachedEnd
  }
}

/// The span's counts to read again: a batch or a deletion touched it.
public struct HomeSpanCountRequest: Hashable, Sendable {
  public let above: HomeOrder
  public let below: HomeOrder
  public let marker: HomeOrder?
  /// Which request this is, so an answer that a newer request or a load overtook is dropped.
  public let number: Int

  public init(above: HomeOrder, below: HomeOrder, marker: HomeOrder?, number: Int) {
    self.above = above
    self.below = below
    self.marker = marker
    self.number = number
  }
}

/// The span's two counts: its stored posts their authors did not delete, and of them those newer than the read marker,
/// each capped (`HomeStoreReads.countCap`).
public struct HomeSpanCounts: Hashable, Sendable {
  public let total: Int
  public let unread: Int
  /// A list with a condition: the reposts among them it cannot judge yet.
  var waiting: [HomeWaitingRepost] = []

  public init(total: Int, unread: Int) {
    self.total = total
    self.unread = unread
  }
}

/// The unread range's count to read: its range changed, or a batch or a deletion may have touched its stored posts.
public struct HomeRangeCountRequest: Hashable, Sendable {
  public let range: HomeUnreadRange
  /// Which request this is, so an answer that a newer request overtook is dropped.
  public let number: Int
  /// The posts the store counts in the range that the list left out for a mute.
  var leftOut = 0

  public init(range: HomeUnreadRange, number: Int) {
    self.range = range
    self.number = number
  }
}

/// The end of the list asks the store for its next page: the posts below the lowest one read, down to `floor`.
public struct HomeOlderRequest: Hashable, Sendable {
  /// `nil`: no post was read yet.
  public let below: HomeOrder?
  public let floor: Int64?
  /// Which request this is.
  public let number: Int

  public init(below: HomeOrder?, floor: Int64?, number: Int) {
    self.below = below
    self.floor = floor
    self.number = number
  }
}

/// A page of older posts, newest first, with its context; `reachedEnd`: the store holds no more down to the floor.
public struct HomeOlderPage: Sendable {
  public var events: [Event]
  public var context: [Event]
  public var reachedEnd: Bool
  /// The muted ones among the page and its context.
  public var muted = HomeMuteVerdict.none
  /// A list with a condition: the last post read, shown or not, and the reposts it cannot judge yet.
  var readTo: HomeOrder?
  var waiting: [HomeWaitingRepost] = []

  public init(events: [Event], context: [Event], reachedEnd: Bool) {
    self.events = events
    self.context = context
    self.reachedEnd = reachedEnd
  }
}
