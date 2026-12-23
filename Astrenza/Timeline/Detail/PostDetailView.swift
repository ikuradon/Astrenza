import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// A post's detail (spec, "Post detail"): the posts it answers, the post itself, large and in full, and its replies.
///
/// A SwiftUI scroll view with lazy rows, not the timeline's container: this list opens at one known row and has no gaps,
/// no unread posts and no restored place, and a row that grows late may move it a little, so the container's batches
/// would bring nothing. No probe judges this screen, so it may use a scroll view, which the other lists may not
/// (`scripts/tests/test_gesture_sources.py`).
struct PostDetailView: View {
  let model: PostDetailModel
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenMedia) private var openMedia
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.accountWriter) private var writer
  @State private var position = ScrollPosition()
  @State private var scrolled = Scrolled()

  /// How far the list is scrolled, and the parents' height that is for. Not observed: nothing draws them.
  @MainActor private final class Scrolled {
    var top: CGFloat = 0
    var parents: CGFloat = 0
  }

  private var source: PostThreadSource { model.source }

  var body: some View {
    GeometryReader { area in
      if let thread = source.thread { conversation(thread, height: area.size.height) }
    }
    .overlay {
      if source.thread == nil, model.problem == nil { ProgressView() }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.thickMaterial, in: .rect(cornerRadius: 12))
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
          .accessibilityIdentifier("post.problem")
      }
    }
    .environment(\.timelineRowActions, actions)
    .navigationTitle("Post")
    .navigationBarTitleDisplayMode(.inline)
  }

  private var actions: TimelineRowActions {
    TimelineRowActions(
      perform: { [source] in source.perform($0) }, openAuthor: { [openAuthor] in openAuthor.handler($0) },
      openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { open($0) })
  }

  /// Any post here opens its own detail; the one shown is open already.
  private func open(_ id: EventID) {
    if id != source.thread?.opened.id { openNote.handler(id) }
  }

  // MARK: Parts

  private func conversation(_ thread: PostThread, height: CGFloat) -> some View {
    ScrollView {
      VStack(spacing: 0) {
        parents(of: thread)
          // Whatever the parents grow by goes above the top edge: the post opens there, and neither a parent that
          // arrives late nor the "N earlier posts" moves what is read. By height, because a scroll position by id
          // does not take effect on the first layout.
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { height in
            position.scrollTo(y: scrolled.top + height - scrolled.parents)
            scrolled.parents = height
          }
        LazyVStack(spacing: 0) {
          opened(thread)
          PostRepliesHeader(asking: model.asking, unanswered: model.unanswered, isEmpty: thread.replies.isEmpty)
          ForEach(thread.replies) { reply in
            row(reply)
            Divider()
          }
        }
        // At least a screen, so the post can sit at the top edge whatever follows it.
        .frame(minHeight: height, alignment: .top)
      }
    }
    .scrollPosition($position)
    .onScrollGeometryChange(for: CGFloat.self) {
      $0.contentOffset.y + $0.contentInsets.top
    } action: { _, top in
      scrolled.top = top
    }
    .refreshable { await model.refresh() }
    .onScrollPhaseChange { _, phase in source.moving(phase != .idle) }
    .accessibilityIdentifier("post.detail")
  }

  private func parents(of thread: PostThread) -> some View {
    let (collapsed, shown) = model.parents
    return VStack(spacing: 0) {
      if collapsed > 0 {
        PostEarlierRow(count: collapsed) { model.showsEarlier = true }
      }
      ForEach(shown) { parent in
        row(parent, isParent: true, continues: collapsed > 0 || parent.id != shown.first?.id)
      }
    }
  }

  @ViewBuilder private func opened(_ thread: PostThread) -> some View {
    let isReply = !thread.parents.isEmpty
    if let post = source.post(thread.opened.id), thread.opened.missing == nil {
      PostDetailOpenedPost(post: post, isReply: isReply)
        .contextMenu { menu(of: post) }
        .onAppear { source.appeared(post.id) }
        .onDisappear { source.disappeared(post.id) }
    } else {
      PostMissingRow(missing: thread.opened.missing ?? .loading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
    Divider()
  }

  /// The menu a long press on a post opens, as in the lists.
  @ViewBuilder private func menu(of post: HomePost) -> some View {
    if let writer, let post = post.drawn {
      ForEach(Array(PostMenuItem.groups(for: post, writer: writer).enumerated()), id: \.offset) { _, group in
        Section {
          ForEach(group, id: \.title) { item in
            Button(item.title, systemImage: item.symbol, role: item.isDestructive ? .destructive : nil) {
              item.perform()
            }
          }
        }
      }
    }
  }

  /// A parent or a reply, in the normal post row; its avatar joined to the posts around it by a line (a parent), or
  /// indented under what it answers (a reply).
  @ViewBuilder private func row(_ entry: PostThread.Entry, isParent: Bool = false, continues: Bool = false) -> some View
  {
    let post = entry.missing == nil ? source.post(entry.id) : nil
    HStack(alignment: .top, spacing: 0) {
      PostReplyIndent(depth: entry.depth)
      Group {
        if let post { HomePostRowContent(post: post) } else { PostMissingRow(missing: entry.missing ?? .loading) }
      }
      .padding(.top, 12)
      // The action buttons under a post bring room of their own.
      .padding(.bottom, post.map { $0.mute == .collapsed } ?? true ? 12 : TimelineLayoutPolicy.postBottomPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 16)
    .contextMenu { if let post { menu(of: post) } }
    .background(alignment: .topLeading) {
      if isParent { PostThreadLine(above: continues, below: true).padding(.leading, 16) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(isParent ? "post.parent" : "post.reply")
    .onAppear { source.appeared(entry.id) }
    .onDisappear { source.disappeared(entry.id) }
  }
}
