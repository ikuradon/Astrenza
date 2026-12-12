import NostrKit
import ResolverCore
import SwiftUI

/// A tap inside a row that its list's source handles.
enum TimelineRowAction: Hashable, Sendable {
  /// A load button in mobile data mode (R7): the job starts on the resolvers of the list the row is in.
  case load(ResolveJob)
  /// A profile header's "more" (true) or "less" (false).
  case expandBio(Bool)
  /// A profile header's list tab.
  case showTab(ProfileListTab)
}

/// What a row's taps reach, set by the list for its rows. Rows are hosted by UIKit cells, which do not inherit the
/// screen's environment, so it is passed explicitly like the gap action; a load goes to the row's own list, not to one
/// handler for the app, so a profile pushed over Home loads into its own list.
struct TimelineRowActions: Sendable {
  let perform: @MainActor @Sendable (TimelineRowAction) -> Void
  let openAuthor: @MainActor @Sendable (PublicKey) -> Void

  static let none = TimelineRowActions(perform: { _ in }, openAuthor: { _ in })
}

/// How the screen around a list opens an author's profile (it owns the navigation stack); a list without one opens
/// nothing.
struct TimelineOpenAuthor: Sendable {
  let handler: @MainActor @Sendable (PublicKey) -> Void

  static let none = TimelineOpenAuthor { _ in }
}

extension EnvironmentValues {
  @Entry var timelineRowActions = TimelineRowActions.none
  @Entry var timelineOpenAuthor = TimelineOpenAuthor.none
}
