import NostrKit

/// Which end of an unloaded part a read loads: the end next to the stretch above it (`newer`), or the end next to the
/// stretch below it (`older`).
public enum HomeLoadEnd: String, Hashable, Sendable, Codable {
  case newer
  case older
}

/// An unloaded part of the window that a read loads.
public enum HomeWindowPart: Hashable, Sendable {
  /// The stored posts between the top stretch and the lower one.
  case span
  /// The stored posts below the lowest stretch.
  case tail
}

/// The shape of the materialized home window (decision 0005, "The window's shape"): the top stretch, at most one span of stored
/// posts no read has loaded with the lower stretch below it, and the tail below the lowest stretch.
///
/// A stretch is a run of loaded posts with no unloaded post inside. Its edges that face an unloaded part are read
/// cursors: the store order of the last post a read returned there, whether or not the materializer accepted it (a
/// post its author deleted, a reply on a profile's "Posts" tab). The top stretch's upper edge is live instead: the
/// newest accepted post, which holds a removed post until its removal applied (`HomeMaterializer.removalApplied(_:)`).
///
/// The span and the lower stretch are one optional value, so there is never a second span and the lower stretch exists
/// exactly when the span does; the tail always faces the lowest stretch.
public struct HomeWindowShape: Hashable, Sendable {
  /// A run of loaded posts, by its read cursors.
  public struct Stretch: Hashable, Sendable {
    /// The upper read cursor; `nil` for the top stretch, whose upper edge is live.
    public internal(set) var upper: HomeOrder?
    /// The lower read cursor; `nil` while no read returned a post.
    public internal(set) var lower: HomeOrder?
  }

  /// Stored posts between the top stretch and the lower one that no read has loaded.
  public struct Span: Hashable, Sendable {
    /// The stored posts it holds, as last counted (capped by the count).
    public internal(set) var total: Int
    /// The read of the span that runs, with the end it loads.
    public internal(set) var read: HomePartRead?
  }

  /// Whether the store may hold posts below the lowest stretch that no read has loaded.
  public enum TailState: Hashable, Sendable {
    /// Every stored post below the lowest stretch was read: what arrives there is appended.
    case exhausted
    /// The end reads the posts below the lowest stretch: what arrives there gets no row.
    case unloaded
  }

  /// The part below the lowest stretch.
  public struct Tail: Hashable, Sendable {
    public internal(set) var state: TailState = .exhausted
    /// The read of the tail that runs.
    public internal(set) var read: HomePartRead?
    /// The oldest second the list shows so far; `nil`: any. What is stored below it gets no row until a read of the
    /// tail lowers it (`beginRead(of:end:floor:)`).
    public internal(set) var appendFloor: Int64?
  }

  struct Split: Hashable, Sendable {
    var span: Span
    var lower: Stretch
  }

  public internal(set) var top = Stretch()
  var split: Split?
  public internal(set) var tail = Tail()

  public init() {}

  public var span: Span? { split?.span }
  /// Present exactly when the span is.
  public var lower: Stretch? { split?.lower }
  /// The stretch the tail faces.
  public var lowest: Stretch { split?.lower ?? top }

  /// The read of `part` that runs.
  public func read(of part: HomeWindowPart) -> HomePartRead? {
    switch part {
    case .span: split?.span.read
    case .tail: tail.read
    }
  }

  mutating func setRead(_ read: HomePartRead?, of part: HomeWindowPart) {
    switch part {
    case .span: split?.span.read = read
    case .tail: tail.read = read
    }
  }

  mutating func setLowestLower(_ cursor: HomeOrder?) {
    if split != nil { split?.lower.lower = cursor } else { top.lower = cursor }
  }
}

/// A read of an unloaded part that runs. A post the materializer classifies into the part meanwhile waits here by id,
/// with the notes its batch held for its cards, until the read applies (`HomeMaterializer.applyRead`) or fails.
public struct HomePartRead: Hashable, Sendable {
  /// The end the read loads; a tail read loads its newer end.
  public let end: HomeLoadEnd
  /// A tail read: the oldest second it reads, the append floor once it applied; `nil`: any.
  let floor: Int64?
  var parked: [EventID: Parked] = [:]

  struct Parked: Hashable, Sendable {
    let event: Event
    /// The events of its batch its cards can show (a quote's note, a repost's target and that target's quote).
    let notes: [EventID: Event]
  }

  init(end: HomeLoadEnd, floor: Int64? = nil) {
    self.end = end
    self.floor = floor
  }

  /// The posts waiting for the read, in id order.
  public var parkedIDs: [EventID] { parked.keys.sorted() }
}

/// What a read of the window first brings (decision 0005, "The window's shape"): the newest page, and around the saved post the
/// page of the lower stretch, with the stored posts between them counted.
public struct HomeWindowRead: Sendable {
  /// The newest page, newest first.
  public var newest: [Event]
  /// The lower stretch's posts (above the saved post, the saved post and below it), newest first; empty: one stretch.
  public var around: [Event]
  /// The stored posts strictly between the two pages, counted after them; 0: the pages touch and form one stretch.
  public var spanTotal: Int
  /// What showing the posts needs from the store (`HomeMaterializer.ingest(_:context:)`).
  public var context: [Event]
  /// The read below the saved post reached its limit: the store holds older posts below it.
  public var tailUnloaded: Bool
  /// The muted ones among all of these events.
  public var muted = HomeMuteVerdict.none
  /// The saved post.
  public var reading: EventID?
  /// How far the read went, where that is further than the posts it brought: a timeline with a condition reads past the
  /// posts it does not show.
  public var edges: Edges?

  public struct Edges: Hashable, Sendable {
    /// The last post read of the newest page, and of the lower stretch from its newer end; `nil` with one stretch.
    public var newest: HomeOrder?
    public var upper: HomeOrder?
    /// The last post read below the saved one.
    public var lowest: HomeOrder?

    public init(newest: HomeOrder? = nil, upper: HomeOrder? = nil, lowest: HomeOrder? = nil) {
      (self.newest, self.upper, self.lowest) = (newest, upper, lowest)
    }
  }

  public init(newest: [Event], around: [Event] = [], spanTotal: Int = 0, context: [Event] = [], tailUnloaded: Bool) {
    self.newest = newest
    self.around = around
    self.spanTotal = spanTotal
    self.context = context
    self.tailUnloaded = tailUnloaded
  }
}

#if DEBUG
  /// A deliberate break of the window's reads, which the package tests must catch.
  public enum HomeWindowMutant: String, Sendable {
    /// A read cursor moves only by the posts the materializer accepted: a page of posts their authors deleted (or of
    /// replies on a profile's "Posts" tab) leaves it, and the next read returns the same page.
    case cursorFollowsAccepted
    /// The posts parked while a read ran are dropped when it applies, though the read covered them.
    case parkedDropped
    /// A post landing in the span is a late insert: it gets a row next to the stretch it sorts by, and the span's
    /// count still counts it.
    case spanPostsAsLateInserts
    /// A post newer than every accepted post is a top insert before the span is checked: below a top stretch whose
    /// posts were all deleted, a post stored in the span gets a row while the span's count counts it too.
    case topClassifiedFirst
  }
#endif
