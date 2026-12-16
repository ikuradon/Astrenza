import ResolverCore

/// A tap inside a row that its list's source handles.
public enum TimelineRowAction: Hashable, Sendable {
  /// A load button in mobile data mode (R7): the job starts on the resolvers of the list the row is in.
  case load(ResolveJob)
  /// A profile header's "more" (true) or "less" (false).
  case expandBio(Bool)
  /// A profile header's list tab.
  case showTab(ProfileListTab)
}
