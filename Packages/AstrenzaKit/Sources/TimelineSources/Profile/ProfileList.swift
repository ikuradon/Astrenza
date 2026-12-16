import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// A profile's two lists (decision 0002, "Profiles"): the author's posts without NIP-10 replies, and every post.
public enum ProfileListTab: String, CaseIterable, Hashable, Sendable {
  case posts
  case replies

  var includesReplies: Bool { self == .replies }

  public var title: String {
    switch self {
    case .posts: String(localized: "Posts")
    case .replies: String(localized: "With replies")
    }
  }
}

/// The last row of a profile list: what a tap on it does now. A fixed height whatever its state, so a tap and its end
/// change no height.
public enum ProfileEnd: Hashable, Sendable {
  /// A page is being fetched (the first one when the profile opens, or an older one).
  case loading
  /// "Load older posts".
  case more
  /// The last page failed (no relay to ask, none answered): its reason; a tap tries again.
  case failed(String)
  /// The last page brought nothing older; a tap tries again.
  case exhausted
  /// The list holds its most posts (`HomeMaterializer.defaultRowCap`): no older page is shown.
  case capped

  public var isTappable: Bool {
    switch self {
    case .more, .failed, .exhausted: true
    case .loading, .capped: false
    }
  }
}

/// What the header row of a profile list draws (`ProfileHeaderRowContent`).
public struct ProfileHeaderRow: Hashable, Sendable {
  public internal(set) var header: ProfileHeader
  public internal(set) var tab: ProfileListTab
  /// The bio as it showed when the user opened it ("more"), `nil` while it is closed: an open bio keeps its text, and so
  /// its height, until "less", whatever newer profile arrives meanwhile.
  public internal(set) var openedBio: ProfileBio?
}

/// A bio's text and the custom emoji it draws.
public struct ProfileBio: Hashable, Sendable {
  public internal(set) var text: String
  public internal(set) var emoji: [String: String]

  public init(text: String, emoji: [String: String]) {
    self.text = text
    self.emoji = emoji
  }
}

/// A profile list's part of a `HomeTimelineSource`: the header row, the end row, and what changed in them since the
/// last tick.
public struct ProfileListState {
  var row: ProfileHeaderRow
  var end: ProfileEnd = .loading
  /// The header and the end row were inserted (the first tick).
  var shown = false
  var headerChanged = false
  var endChanged = false
  /// The bio was opened or closed and the change has not applied yet.
  var bioRequest: ProfileBioChange?
  /// The end row's load fills a list that showed no post when it began (`HomeTimelineSource.beginEndFill()`).
  public internal(set) var endFill: ProfileEndFill?
  /// Where a tap in the header or on the end row goes (the profile's model).
  public var actions: ((ProfileListAction) -> Void)?

  public static let headerRowID = TimelineRowID("profile-header")
  /// The header sorts before every post: newer than any time, the lowest id.
  static let headerKey = HomeOrder(createdAt: .max, id: lowestID)

  private static let lowestID: EventID = {
    guard let id = EventID(hex: String(repeating: "0", count: 64)) else { preconditionFailure("the lowest event id") }
    return id
  }()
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

/// A tap in a profile list that its model handles: it reaches both lists (the bio's state) or the screen (the tab).
public enum ProfileListAction: Hashable, Sendable {
  case expandBio(Bool)
  case showTab(ProfileListTab)
  case loadOlder
}
