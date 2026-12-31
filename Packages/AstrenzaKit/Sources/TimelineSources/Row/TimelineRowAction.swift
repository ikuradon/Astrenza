import NostrKit
import ResolverCore

/// A tap inside a row that its list's source handles.
public enum TimelineRowAction: Hashable, Sendable {
  /// A load button in mobile data mode (R7): the job starts on the resolvers of the list the row is in.
  case load(ResolveJob)
  /// The reveal of what a content warning covers, in the row of this post (a note's own, or the note a repost draws), or
  /// of the post a muted row stands for: a user-started height change of that row, declared.
  case revealPost(EventID)
  /// A quote card's reveal of its note's content warning, in the row of this post (a note's own quote, or the quote of
  /// the note a repost draws): a user-started height change of that row, declared.
  case revealQuote(EventID)
  /// The user hid a post in this row, and the account's mutes have it already: the row leaves the list, or folds to one
  /// line where muted posts do.
  case hide(EventID, row: EventID)
  /// A profile header's "more" (true) or "less" (false).
  case expandBio(Bool)
  /// A profile header's list tab.
  case showTab(ProfileListTab)
  /// The line under a profile's pinned post: the other pinned ones.
  case showPins
  /// A row of Mentions: everybody who reacted to its post, or reposted it, the ones the row tells of first.
  case showPeople(EventID, PostReactionsPart)
  /// A tap in a post's detail.
  case conversation(PostThreadAction)
}
