import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// A profile's lists (decision 0002, "Profiles"): the author's posts without NIP-10 replies, every post, those of their
/// own with a picture or a video, replies too, and their reposts.
public enum ProfileListTab: String, CaseIterable, Hashable, Sendable {
  case posts
  case replies
  case media
  case reposts

  var includesReplies: Bool { self != .posts }

  /// What of the author's posts it shows, as a timeline with that condition judges them; `nil`: everything.
  var condition: HomeCondition? {
    switch self {
    case .posts, .replies: nil
    case .media: HomeCondition(.media)
    case .reposts: HomeCondition(.reposts)
    }
  }

  public var title: String {
    switch self {
    case .posts: String(localized: "Posts")
    case .replies: String(localized: "With replies")
    case .media: String(localized: "Media")
    case .reposts: String(localized: "Reposts")
    }
  }
}

/// What the header row of a profile list draws (`ProfileHeaderRowContent`).
public struct ProfileHeaderRow: Hashable, Sendable {
  public internal(set) var header: ProfileHeader
  public internal(set) var tab: ProfileListTab
  /// The bio as it showed when the user opened it ("more"), `nil` while it is closed: an open bio keeps its text and the
  /// names in it, and so its height, until "less", whatever newer profile arrives meanwhile.
  public internal(set) var openedBio: ProfileBio?
  /// What the height of the closed header is for. It follows the header when nobody reads below it (`fitRoom(_:)`),
  /// and until then what is newer is drawn in the room there is.
  public internal(set) var room: ProfileRoom

  init(header: ProfileHeader, tab: ProfileListTab) {
    (self.header, self.tab, room) = (header, tab, ProfileRoom(for: header))
  }
}

/// A bounded list's part of a `HomeTimelineSource`: the end row, a profile's header row, and what changed in them since
/// the last tick.
public struct ProfileListState {
  /// `nil`: the list starts with its newest post (Mentions, a hashtag), or somewhere in the middle (posts around a moment).
  var row: ProfileHeaderRow?
  /// The hashtag whose posts these are.
  var hashtag: String?
  /// Whose posts these are, in a list without a header.
  var author: PublicKey?
  /// Newer posts than the list has, for one that began in the middle: the next ones load as the reader comes near its
  /// first row.
  var newer = NewerPosts.none
  /// What the model says of loading older posts.
  var end: TimelineEnd = .loading
  /// Older pages in a row that brought no row, and the rows the list had when the one that runs was asked.
  var fruitless = 0
  var rowsAtLoad: Int?
  /// The stretches between shown posts whose posts may be missing, and the newest second of each asked for.
  var holes: [ClosedRange<Int64>] = []
  var askedHoles: Set<Int64> = []
  /// The header and the end row were inserted (the first tick).
  var shown = false
  var headerChanged = false
  var endChanged = false
  /// The newest post while it is on screen, as the model heard it last (a list without a header).
  var newestShown: HomeOrder?
  /// The bio was opened or closed and the change has not applied yet.
  var bioRequest: ProfileBioChange?
  /// The end row's load fills a list that showed no post when it began (`HomeTimelineSource.beginEndFill()`).
  public internal(set) var endFill: ProfileEndFill?
  /// The reader has touched or scrolled the list: until then the profile is still opening, and a pinned post goes in
  /// at once.
  var moved = false
  /// What is pinned now, until it may show (`HomeTimelineSource.takePins()`), and whether a pull asked for it.
  var waitingPins: ProfilePins?
  var pinsAsked = false
  /// A pull, or whoever just wrote the profile, asked for the room the header needs.
  var roomAsked = false
  /// Where a tap in the header or on the end row goes (the profile's model).
  public var actions: ((ProfileListAction) -> Void)?

  static let fruitlessPages = 5

  /// What the end row says: older posts that load by themselves are loading, whether or not a page runs now.
  var shownEnd: TimelineEnd {
    end == .more && fruitless < Self.fruitlessPages ? .loading : end
  }

  public static let headerRowID = TimelineRowID("profile-header")
  /// The header sorts before every post: newer than any time, the lowest id.
  static let headerKey = HomeOrder(createdAt: .max, id: lowestID)

  private static let lowestID: EventID = {
    guard let id = EventID(hex: String(repeating: "0", count: 64)) else { preconditionFailure("the lowest event id") }
    return id
  }()
}

/// Whether there are posts above a list's first one that it did not ask for yet.
public enum NewerPosts: Hashable, Sendable {
  case none
  case more
  case loading
}

/// The end row's load on a list that showed no post: it runs, or it ended and the updates received before its end (the
/// first `updates` the list holds) still take the fill in the next tick, however late that tick comes (a hidden tab
/// does not tick); those received after it are late inserts again.
public enum ProfileEndFill: Hashable, Sendable {
  case running
  case finishing(updates: Int)
}

/// The user opened ("more") or closed ("less") the bio.
enum ProfileBioChange: Hashable, Sendable {
  case open
  case close
}

/// What a profile list asks its model for: a tap that reaches every list (the bio's state) or the screen (the tab), or
/// posts to load.
public enum ProfileListAction: Hashable, Sendable {
  case expandBio(Bool)
  case showTab(ProfileListTab)
  case showPage(ProfilePage)
  /// Everybody who did something with a post, beginning with this part of it.
  case showPeople(EventID, PostReactionsPart)
  case loadOlder
  /// The reader came near the first row of a list that has newer posts to ask for (`NewerPosts.more`).
  case loadNewer
  /// The reader came near a stretch whose posts may be missing.
  case loadHole(ClosedRange<Int64>)
  /// The newest post of a list without a header came on screen, or left it (`nil`).
  case showsNewest(HomeOrder?)
}
