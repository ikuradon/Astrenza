/// What the screen that hosts a timeline adds to it, apart from its definition (decision 0005, section 3): a header
/// above the rows is the screen's too, held by the source (`HomeTimelineSource.profile`).
struct TimelineScreen: Hashable, Sendable {
  /// The tab shows an unread badge and the list "N new" (Home); a profile counts neither.
  var countsUnread: Bool
}
