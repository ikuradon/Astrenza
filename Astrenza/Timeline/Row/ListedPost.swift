import HomeTimeline
import Resolvers
import SwiftUI
import TimelineSources

/// A post in a list SwiftUI draws (the search, a profile's other pinned posts): its row, and the menu of a long press,
/// which a timeline's container has of its own, as it has those of a long press on a button or a part of a row.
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

  /// Gives this part of a row a long press of its own: here SwiftUI's menu, in a timeline a mark that its container finds.
  func pressed(_ part: PressedPart) -> some View { modifier(PressedPartMenu(part: part)) }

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

private struct PressedPartMenu: ViewModifier {
  let part: PressedPart
  @Environment(\.showsPressMenus) private var isShown
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.pictureRoute) private var route

  func body(content: Content) -> some View {
    if isShown, let writer {
      switch part {
      case .person(let person):
        content.contentShape(.contextMenuPreview, Circle())
          .contextMenu {
            MenuItems { PersonMenu.card(of: person, writer: writer, open: actions.openAuthor) }
          } preview: {
            PersonCard(person: person, reading: writer.glance(at: person.key)).environment(\.pictureRoute, route)
          }
      case .link(let url):
        content.contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
          .contextMenu { MenuItems { PostMenuItem.linkCard(url, writer: writer) } }
      }
    } else {
      content.background { PressAnchor(part: part) }
    }
  }
}
