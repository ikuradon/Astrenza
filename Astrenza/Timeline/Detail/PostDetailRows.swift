import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The opened post: its author over the full width, its whole text larger than a row's, its media, the exact date and
/// time, and the action buttons at the places they have under every other post. A content warning covers it until it is
/// tapped. With cards it is several rows (`HomePostPart`), which look like one.
struct PostDetailOpenedPost: View {
  let post: HomePost
  let part: HomePostPart
  /// It has parents above: a line joins its avatar to theirs.
  let isReply: Bool
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.rowLook) private var look

  /// Between the author, what the post says, and its date.
  private static let spacing: CGFloat = 12

  var body: some View {
    switch part {
    case .whole:
      VStack(alignment: .leading, spacing: Self.spacing) {
        author
        HomePostBody(post: post, row: post.id, isOpened: true).frame(maxWidth: .infinity, alignment: .leading)
        if post.article != nil, !post.isCovered { ReadArticleButton(post: post) }
        foot
      }
      .padding(.bottom, TimelineLayoutPolicy.postBottomPadding)
      .modifier(begins)
    case .head(let runs):
      VStack(alignment: .leading, spacing: Self.spacing) {
        author
        if post.contentWarning != nil || !runs.isEmpty {
          VStack(alignment: .leading, spacing: look.bodySpacing) {
            if let warning = post.contentWarning { OpenWarningLine(warning: warning, isWhole: true) }
            if !runs.isEmpty { text(runs) }
          }
        } else {
          // The next row brings the rest.
          Color.clear.frame(height: 0).padding(.bottom, -look.bodySpacing)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(begins)
    case .text(let runs):
      text(runs).modifier(PostDetailPart(room: look.bodySpacing))
    case .media:
      if case .media(let media) = post.body {
        HomeMediaView(post: post, media: media).modifier(PostDetailPart(room: look.bodySpacing))
      }
    case .more:
      Text("The other quotes and links can be opened from the text.")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PostDetailPart(room: look.bodySpacing))
        .accessibilityIdentifier("post.more.cards")
    case .foot:
      VStack(alignment: .leading, spacing: Self.spacing) { foot }
        .padding(.bottom, TimelineLayoutPolicy.postBottomPadding)
        .modifier(PostDetailPart(room: Self.spacing))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("post.opened.foot")
    // Its row draws the post that has it (`PostDetailCard`).
    case .card: EmptyView()
    }
  }

  @ViewBuilder private var author: some View {
    PostDetailAuthor(post: post)
    ReplyingToLine(answered: post.answered).environment(\.replyingTo, .goesUp)
  }

  private func text(_ runs: [HomeTextRun]) -> some View {
    HomePostText(post: post, stretch: runs, length: .full, style: .title3, font: .title3)
      .accessibilityIdentifier("row.text")
  }

  @ViewBuilder private var foot: some View {
    Group {
      if let client = post.client {
        // Beside the date where both fit, else below it.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) {
            shownDate.lineLimit(1)
            via(client)
          }
          VStack(alignment: .leading, spacing: 2) {
            shownDate
            via(client)
          }
        }
      } else {
        shownDate
      }
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    VStack(spacing: 4) {
      Divider()
      // A row's text, and with it the buttons, begin beside the picture.
      HomeActionBar(post: post, isOpened: true).padding(.leading, avatar + 10)
    }
  }

  private var shownDate: some View { date.accessibilityIdentifier("post.date") }

  /// What the post says of the app it was written with.
  private func via(_ client: String) -> some View {
    Text("via \(client)", comment: "Under an opened post, behind its date: the app it was written with")
      .lineLimit(1)
      .accessibilityIdentifier("post.via")
  }

  private var date: Text {
    let date = Text(Date(written: post.createdAt), format: Date.FormatStyle(date: .long, time: .shortened))
    guard post.isProtected else { return date }
    return Text(
      "\(date)  \(Image(systemName: ProtectedMark.symbol)) Protected",
      comment: "Under an opened post: its date, a small shield, and that its author does not want others to pass it on")
  }

  private var begins: PostDetailBeginning { PostDetailBeginning(isReply: isReply) }
}

/// The top of the opened post, with the line to the post it answers.
private struct PostDetailBeginning: ViewModifier {
  let isReply: Bool
  @Environment(\.rowLook) private var look

  func body(content: Content) -> some View {
    content
      .modifier(PostDetailPart(room: look.margin))
      .background(alignment: .topLeading) {
        if isReply { PostThreadLine(above: true, below: false).padding(.leading, 16) }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("post.opened")
  }
}

/// A row of the opened post, with `room` above it.
struct PostDetailPart: ViewModifier {
  let room: CGFloat
  @Environment(\.rowLook) private var look

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 16)
      // It is looked at by itself: its pictures are as large as they get.
      .environment(\.rowLook, RowLook(density: look.density))
      .padding(.top, room)
  }
}

/// One of the opened post's cards: `card` has a quote or a link, and nothing else (`HomePost.opened(_:)`).
struct PostDetailCard: View {
  let card: HomePost
  @Environment(\.rowLook) private var look

  var body: some View {
    Group {
      if let link = card.link {
        HomeLinkCard(url: link, post: card)
      } else {
        HomeQuoteCard(post: card, row: card.id)
      }
    }
    .modifier(PostDetailPart(room: look.bodySpacing))
  }
}

/// An article is read on the web: the app shows what describes it, not its text.
private struct ReadArticleButton: View {
  let post: HomePost
  @Environment(\.accountWriter) private var writer

  var body: some View {
    Button {
      Task {
        guard let address = await writer?.address(of: post), let page = WebLinks.page(of: address) else { return }
        WebLinks.open(page)
      }
    } label: {
      Label("Read the article", systemImage: "safari").frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .accessibilityHint("Opens the page")
    .accessibilityIdentifier("post.article.read")
  }
}

/// The avatar and the two name lines every row has.
private struct PostDetailAuthor: View {
  let post: HomePost
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.picturesWait
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    HStack(spacing: 10) {
      HomeAvatar(
        author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, waiting: waiting,
        verdict: post.resolved.nip05)
      Button {
        actions.openAuthor(post.author)
      } label: {
        HomePersonLines(
          person: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady,
          verdict: post.resolved.nip05
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("post.author")
    }
  }
}

/// Between the post and its replies, one line whatever it says: how many there are, that relays are asked, or that there
/// are none. The planet of the asking is the button's at the top.
struct PostRepliesHeader: View {
  let replies: PostThreadReplies
  @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 40

  var body: some View {
    text
      .accessibilityIdentifier("post.replies")
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: height)
  }

  private var text: Text {
    // None that shows yet, only the places of some.
    if !replies.isEmpty, replies.count < 1 { return Text("Replies") }
    guard replies.isEmpty else {
      return replies.isAtLeast ? Text("\(replies.count) or more replies") : Text("\(replies.count) replies")
    }
    return switch replies.status {
    case .looking: Text("Looking for replies")
    case .complete: Text("No replies yet")
    // The row below says why, and asks again.
    case .unanswered, .more: Text("No replies found")
    }
  }
}

/// The parents collapsed above the nearest ones; a tap shows them.
struct PostEarlierRow: View {
  let count: Int
  let open: () -> Void
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize

  var body: some View {
    Button(action: open) {
      HStack(spacing: 10) {
        Image(systemName: "ellipsis")
          .rotationEffect(.degrees(90))
          .frame(width: column)
          .foregroundStyle(.secondary)
        Text("\(count) earlier posts")
          .foregroundStyle(.tint)
        Spacer(minLength: 0)
      }
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 16)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("post.earlier")
  }
}

/// The place of a post that cannot be shown, and why.
struct PostMissingRow: View {
  let missing: PostThread.Missing
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol)
        .frame(width: column, height: column)
        .background(Color(.secondarySystemBackground), in: .circle)
      text
      Spacer(minLength: 0)
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("post.missing")
  }

  private var text: Text {
    switch missing {
    case .loading: Text("Loading post")
    case .notFound where ResolverDisplay.shared.ownRelaysOnly:
      Text("This post could not be found. Only your own relays were asked.")
    case .notFound: Text("This post could not be found")
    case .failed: Text("This post could not be loaded. Pull down to try again.")
    case .deleted: Text("This post was deleted")
    case .unsupported(let kind): Text("This kind of post cannot be shown yet (kind \(String(kind)))")
    }
  }

  private var symbol: String {
    switch missing {
    case .loading: "ellipsis"
    case .notFound: "questionmark"
    case .failed: "exclamationmark.triangle"
    case .deleted: "trash"
    case .unsupported: "doc"
    }
  }
}

/// The line that joins the avatars of a chain of posts, drawn behind a row: from its top to the avatar, and from the
/// avatar to its bottom.
struct PostThreadLine: View {
  let above: Bool
  let below: Bool
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.rowLook) private var look

  var body: some View {
    VStack(spacing: 0) {
      Rectangle().fill(above ? Color.gray.opacity(0.3) : .clear).frame(width: 2, height: look.margin - 4)
      Color.clear.frame(width: 2, height: avatar + 8)
      Rectangle().fill(below ? Color.gray.opacity(0.3) : .clear).frame(width: 2)
    }
    .frame(width: avatar)
    .accessibilityHidden(true)
  }
}
