import Foundation
import HTTPFetch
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
  private let opensNote: @MainActor @Sendable (PostName, NoteHints?) -> Void
  /// A tap on a hashtag, in lower case: the list of the posts that have it.
  let openHashtag: @MainActor @Sendable (String) -> Void
  /// A tap on a web link, or on its card.
  let openWeb: @MainActor @Sendable (URL) -> Void

  init(
    perform: @escaping @MainActor @Sendable (TimelineRowAction) -> Void,
    openAuthor: @escaping @MainActor @Sendable (PublicKey) -> Void,
    openMedia: @escaping @MainActor @Sendable (MediaViewerItem) -> Void = { _ in },
    openNote: @escaping @MainActor @Sendable (PostName, NoteHints?) -> Void = { _, _ in },
    openHashtag: @escaping @MainActor @Sendable (String) -> Void = { _ in },
    openWeb: @escaping @MainActor @Sendable (URL) -> Void = { WebLinks.open($0) }
  ) {
    self.perform = perform
    self.openAuthor = openAuthor
    self.openMedia = openMedia
    opensNote = openNote
    self.openHashtag = openHashtag
    self.openWeb = openWeb
  }

  static let none = TimelineRowActions(perform: { _ in }, openAuthor: { _ in })

  /// `hints`: where the address that was tapped says the post is.
  @MainActor func openNote(_ post: PostName, hints: NoteHints? = nil) { opensNote(post, hints) }
}

/// How the screen around a list opens an author's profile (it owns the navigation stack); a list without one opens
/// nothing.
struct TimelineOpenAuthor: Sendable {
  let handler: @MainActor @Sendable (PublicKey) -> Void

  static let none = TimelineOpenAuthor { _ in }
}

/// How the screen around a list opens a post's detail (it owns the navigation stack); a list without one opens nothing.
struct TimelineOpenNote: Sendable {
  /// With where the address that was tapped says the post is, if one was.
  let handler: @MainActor @Sendable (PostName, NoteHints?) -> Void

  static let none = TimelineOpenNote { _, _ in }
}

/// How the screen around a list opens a hashtag's list (it owns the navigation stack); a list without one opens nothing.
struct TimelineOpenHashtag: Sendable {
  let handler: @MainActor @Sendable (String) -> Void

  static let none = TimelineOpenHashtag { _ in }
}

/// How the app shows a post's pictures and videos full screen (`MediaViewerOverlay`); a list without one opens nothing.
struct TimelineOpenMedia: Sendable {
  let handler: @MainActor @Sendable (MediaViewerItem) -> Void

  static let none = TimelineOpenMedia { _ in }
}

/// A post's media as the viewer pages through them, pictures and videos in the post's order, from the one tapped.
struct MediaViewerItem: Hashable, Sendable {
  private(set) var media: [HomeMedia]
  private(set) var index: Int
  /// A video plays from the tap. Not from one on "+N", which covers its play mark: it asks for the rest.
  let plays: Bool
  /// The boxes it was opened from; `nil`: it fades in and out.
  let place: MediaPlace?
  /// Whose drawn landscape is shown in place of a post's media (`StellaridBanner`). Not an address among the media: an
  /// event could name it.
  private(set) var landscape: PublicKey?
  /// The pictures themselves, one for each of `media`, when they are of a post that is still being written
  /// (`ComposerPictures.viewed`); `nil` among them: its file cannot be read. Their media have no address, so there is
  /// nothing to ask a server for, to copy or to share.
  let drafted: [DecodedImage?]?

  init?(
    media: [HomeMedia], tapped: Int, plays: Bool = true, place: MediaPlace? = nil, drafted: [DecodedImage?]? = nil
  ) {
    guard media.indices.contains(tapped) else { return nil }
    self.media = media
    self.drafted = drafted
    self.plays = plays
    self.place = place
    index = tapped
  }

  init(landscapeOf person: PublicKey) {
    (media, index, plays, place, drafted) = ([HomeMedia(url: "", isVideo: false)], 0, false, nil, nil)
    landscape = person
  }

  var shown: HomeMedia { media[index] }
  var hasPrevious: Bool { index > 0 }
  var hasNext: Bool { index < media.count - 1 }

  /// With what the app knows of the pictures beyond the post's own words: until one is there, the viewer shows of it
  /// what its box does.
  func knowing(_ post: HomePost) -> MediaViewerItem {
    var item = self
    item.media = media.map { item in
      let size = post.pictureSize(of: item)
      return HomeMedia(
        url: item.url, isVideo: item.isVideo, width: size?.width, height: size?.height, alt: item.alt,
        blurhash: post.blurhash(of: item))
    }
    return item
  }

  /// The neighbour `step` further on; `nil` past either end.
  func paged(by step: Int) -> MediaViewerItem? {
    MediaViewerItem(media: media, tapped: index + step, plays: plays, place: place, drafted: drafted)
  }
}

extension HomeMedia {
  /// What VoiceOver says of it: the post's own words for it, and always when it is a video.
  var spokenLabel: String {
    guard isVideo else { return alt ?? String(localized: "Picture") }
    return alt.map { String(localized: "Video: \($0)") } ?? String(localized: "Video")
  }
}

extension EnvironmentValues {
  @Entry var timelineRowActions = TimelineRowActions.none
  @Entry var timelineOpenAuthor = TimelineOpenAuthor.none
  @Entry var timelineOpenMedia = TimelineOpenMedia.none
  @Entry var timelineOpenNote = TimelineOpenNote.none
  @Entry var timelineOpenHashtag = TimelineOpenHashtag.none
}
