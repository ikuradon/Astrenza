import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// What a row's taps reach, set by the list for its rows. Rows are hosted by UIKit cells, which do not inherit the
/// screen's environment, so it is passed explicitly like the gap action; a load goes to the row's own list, not to one
/// handler for the app, so a profile pushed over Home loads into its own list.
struct TimelineRowActions: Sendable {
  let perform: @MainActor @Sendable (TimelineRowAction) -> Void
  let openAuthor: @MainActor @Sendable (PublicKey) -> Void
  /// A tap on a media box: the full-screen viewer over the app (`MediaViewerOverlay`).
  let openMedia: @MainActor @Sendable (MediaViewerItem) -> Void
  /// A tap that opens a post's detail: a post's text, a link to a note, a quote card's note.
  let openNote: @MainActor @Sendable (EventID) -> Void
  /// A tap on a hashtag, in lower case: the list of the posts that have it.
  let openHashtag: @MainActor @Sendable (String) -> Void

  init(
    perform: @escaping @MainActor @Sendable (TimelineRowAction) -> Void,
    openAuthor: @escaping @MainActor @Sendable (PublicKey) -> Void,
    openMedia: @escaping @MainActor @Sendable (MediaViewerItem) -> Void = { _ in },
    openNote: @escaping @MainActor @Sendable (EventID) -> Void = { _ in },
    openHashtag: @escaping @MainActor @Sendable (String) -> Void = { _ in }
  ) {
    self.perform = perform
    self.openAuthor = openAuthor
    self.openMedia = openMedia
    self.openNote = openNote
    self.openHashtag = openHashtag
  }

  static let none = TimelineRowActions(perform: { _ in }, openAuthor: { _ in })
}

/// How the screen around a list opens an author's profile (it owns the navigation stack); a list without one opens
/// nothing.
struct TimelineOpenAuthor: Sendable {
  let handler: @MainActor @Sendable (PublicKey) -> Void

  static let none = TimelineOpenAuthor { _ in }
}

/// How the screen around a list opens a post's detail (it owns the navigation stack); a list without one opens nothing.
struct TimelineOpenNote: Sendable {
  let handler: @MainActor @Sendable (EventID) -> Void

  static let none = TimelineOpenNote { _ in }
}

/// How the screen around a list opens a hashtag's list (it owns the navigation stack); a list without one opens nothing.
struct TimelineOpenHashtag: Sendable {
  let handler: @MainActor @Sendable (String) -> Void

  static let none = TimelineOpenHashtag { _ in }
}

/// How the app shows a post's pictures full screen (`MediaViewerOverlay`); a list without one opens nothing.
struct TimelineOpenMedia: Sendable {
  let handler: @MainActor @Sendable (MediaViewerItem) -> Void

  static let none = TimelineOpenMedia { _ in }
}

/// The pictures of a post the viewer shows (its videos are not: there is no player), the one tapped first, and their
/// `imeta alt`.
struct MediaViewerItem: Hashable, Sendable {
  let pictures: [String]
  let alts: [String?]
  var index: Int

  /// The pictures of `media`, from the one at `tapped`; `nil` when that one is a video.
  init?(media: [HomeMedia], tapped: Int) {
    guard media.indices.contains(tapped), !media[tapped].isVideo else { return nil }
    let pictures = media.enumerated().filter { !$0.element.isVideo }
    self.pictures = pictures.map(\.element.url)
    alts = pictures.map(\.element.alt)
    index = pictures.firstIndex { $0.offset == tapped } ?? 0
  }

  var url: String { pictures[index] }
  var alt: String? { alts[index] }
}

extension EnvironmentValues {
  @Entry var timelineRowActions = TimelineRowActions.none
  @Entry var timelineOpenAuthor = TimelineOpenAuthor.none
  @Entry var timelineOpenMedia = TimelineOpenMedia.none
  @Entry var timelineOpenNote = TimelineOpenNote.none
  @Entry var timelineOpenHashtag = TimelineOpenHashtag.none
}
