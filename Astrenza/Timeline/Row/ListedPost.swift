import HomeTimeline
import SwiftUI
import TimelineSources

/// A post in a list SwiftUI draws (the search, a profile's other pinned posts): its row, and the menu of a long press,
/// which a timeline's container has of its own.
struct ListedPost: View {
  let post: HomePost
  let source: PostRowsSource
  let identifier: String
  @Environment(\.accountWriter) private var writer

  var body: some View {
    VStack(spacing: 0) {
      HomePostRowContent(post: post)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, post.mute == .collapsed ? 12 : TimelineLayoutPolicy.postBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu { PostMenuButtons(post: post, writer: writer) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
      Divider()
    }
    .onAppear { source.appeared(post.id) }
    .onDisappear { source.disappeared(post.id) }
  }
}

extension View {
  /// What the taps in the posts of `source` reach.
  func listedPostActions(_ source: PostRowsSource) -> some View { modifier(ListedPostActions(source: source)) }
}

private struct ListedPostActions: ViewModifier {
  let source: PostRowsSource
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenMedia) private var openMedia
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.timelineOpenHashtag) private var openHashtag

  func body(content: Content) -> some View {
    content.environment(
      \.timelineRowActions,
      TimelineRowActions(
        perform: { [source] in source.perform($0) }, openAuthor: { [openAuthor] in openAuthor.handler($0) },
        openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { [openNote] in openNote.handler($0) },
        openHashtag: { [openHashtag] in openHashtag.handler($0) }))
  }
}
