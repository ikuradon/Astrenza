import HomeTimeline
import SwiftUI
import TimelineSources

/// A post in a list SwiftUI draws (the search, a profile's other pinned posts): its row, and the menu of a long press,
/// which a timeline's container has of its own, as it has those of a long press on a button.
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
        .contextMenu { PostMenuButtons(post: post, writer: writer, open: actions.openNote) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
      Divider()
    }
    .onAppear { source.appeared(post.id) }
    .onDisappear { source.disappeared(post.id) }
  }
}

extension EnvironmentValues {
  /// The list is drawn by SwiftUI, so a button under a post brings the menu of its long press itself (`pressMenu`). A
  /// timeline's container finds the button under the finger instead: a gesture in its rows could hold its pan back.
  @Entry var showsPressMenus = false
}

extension View {
  /// The room around a post in a list SwiftUI draws: that of a timeline's row.
  func listedPostPadding(of post: HomePost, _ look: RowLook) -> some View {
    padding(.horizontal, 16)
      .padding(.top, look.margin)
      .padding(.bottom, post.mute.isOneLine ? look.margin : TimelineLayoutPolicy.postBottomPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The menu of a long press on this button, in a list SwiftUI draws.
  func pressMenu(_ menu: PostMenu?, at place: PostBarPlace) -> some View {
    modifier(PressMenu(menu: menu, place: place))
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
    content.environment(\.showsPressMenus, true).environment(
      \.timelineRowActions,
      TimelineRowActions(
        perform: { [source] in source.perform($0) }, openAuthor: { [openAuthor] in openAuthor.handler($0) },
        openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { [openNote] in openNote.handler($0) },
        openHashtag: { [openHashtag] in openHashtag.handler($0) }))
  }
}

private struct PressMenu: ViewModifier {
  let menu: PostMenu?
  let place: PostBarPlace
  @Environment(\.showsPressMenus) private var isShown

  func body(content: Content) -> some View {
    if isShown { content.contextMenu { PostMenuButtons(menu, at: place) } } else { content }
  }
}
