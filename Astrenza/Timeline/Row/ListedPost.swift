import HomeTimeline
import Resolvers
import SwiftUI
import TimelineSources

/// A post in a list SwiftUI draws (the search, a profile's other pinned posts): its row, and the menu of a long press,
/// which a timeline's container has of its own. The post has one menu, wherever the finger rests: a `List` takes one
/// `.contextMenu` for a whole row, also when it stands on a button in it.
struct ListedPost: View {
  let post: HomePost
  let source: PostRowsSource
  let identifier: String
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look

  var body: some View {
    VStack(spacing: 0) {
      HomePostRowContent(post: post)
        .listedPostPadding(of: post, look)
        .contextMenu { PostMenuButtons(post: post, writer: writer, actions: actions) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
      Divider()
    }
    .onAppear { source.appeared(post.id) }
    .onDisappear { source.disappeared(post.id) }
  }
}

extension View {
  /// The room around a post in a list SwiftUI draws: that of a timeline's row.
  func listedPostPadding(of post: HomePost, _ look: RowLook) -> some View {
    padding(.horizontal, 16)
      .padding(.top, look.margin)
      .padding(.bottom, post.mute.isOneLine ? look.margin : TimelineLayoutPolicy.postBottomPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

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
        openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { [openNote] in openNote.handler($0, $1) },
        openHashtag: { [openHashtag] in openHashtag.handler($0) }))
  }
}
