import HomeTimeline
import Resolvers
import SwiftUI
import TimelineSources

/// A post in a list SwiftUI draws (the search, a profile's other pinned posts): its row, which has one menu, wherever the
/// finger rests (`ListedPostMenus`), and can be dragged into another app.
struct ListedPost: View {
  let post: HomePost
  let source: PostRowsSource
  let identifier: String
  @Environment(\.accountWriter) private var writer
  @Environment(\.rowLook) private var look

  var body: some View {
    VStack(spacing: 0) {
      HomePostRowContent(post: post)
        .listedPostPadding(of: post, look)
        .background { ListedPostMark(post: post) }
        // SwiftUI's own, as the list is: a drag interaction of ours beside the menu's is never asked there.
        .onDrag { DraggedPost.provider(of: post.drawn, by: writer) }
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
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenMedia) private var openMedia
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.timelineOpenHashtag) private var openHashtag

  func body(content: Content) -> some View {
    let actions = TimelineRowActions(
      perform: { [source] in source.perform($0) }, openAuthor: { [openAuthor] in openAuthor.handler($0) },
      openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { [openNote] in openNote.handler($0, $1) },
      openHashtag: { [openHashtag] in openHashtag.handler($0) })
    content
      .environment(\.timelineRowActions, actions)
      .background { ListedPostMenus(writer: writer, actions: actions).accessibilityHidden(true) }
      .overlay { TouchSign { RowPress.begins($0) }.accessibilityHidden(true) }
  }
}
