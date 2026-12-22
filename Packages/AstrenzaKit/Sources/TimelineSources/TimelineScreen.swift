/// What the screen that hosts a timeline adds to it, apart from its definition (decision 0005, section 3): a header
/// above the rows is the screen's too, held by the source (`HomeTimelineSource.profile`).
struct TimelineScreen: Hashable, Sendable {
  /// The list has a reading position: it shows the unread pill and follows the newest post at its top (Home); a profile
  /// does neither.
  var countsUnread: Bool
}
