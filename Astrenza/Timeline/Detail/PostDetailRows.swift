import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The opened post: its author over the full width, its whole text larger than a row's, its media, link card and quote,
/// the exact date and time, and the action buttons. A content warning covers it until it is tapped.
struct PostDetailOpenedPost: View {
  let post: HomePost
  /// It has parents above: a line joins its avatar to theirs.
  let isReply: Bool
  let reveal: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      PostDetailAuthor(post: post)
      if let warning = post.contentWarning {
        PostDetailCover(warning: warning, reveal: reveal)
      } else {
        HomePostBody(post: post, row: post.id)
          .environment(\.postTextUnfolded, true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      Text(
        Date(timeIntervalSince1970: TimeInterval(post.createdAt)),
        format: Date.FormatStyle(date: .long, time: .shortened)
      )
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .accessibilityIdentifier("post.date")
      Divider()
      PostDetailActionBar()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(alignment: .topLeading) {
      if isReply { PostThreadLine(above: true, below: false).padding(.leading, 16) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("post.opened")
  }
}

/// The avatar, the name with its NIP-05 badge, and under it the address, else the short key.
private struct PostDetailAuthor: View {
  let post: HomePost
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.mobileData
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    HStack(spacing: 10) {
      HomeAvatar(author: post.author, profile: post.profile, waiting: waiting)
      Button {
        actions.openAuthor(post.author)
      } label: {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            name.font(.headline)
            if post.resolved.nip05 == .verified {
              Image(systemName: "checkmark.seal.fill").font(.footnote).foregroundStyle(.tint)
                .accessibilityLabel("Verified address")
            }
          }
          if let address { Text(verbatim: address).font(.subheadline).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("post.author")
    }
  }

  /// The NIP-05 address, else the short key, unless that stands in for the name already.
  private var address: String? {
    if let nip05 = post.profile?.nip05 { return "\(nip05)" }
    return post.profile?.name == nil ? nil : HomeKeyLabel.short(post.author)
  }

  private var name: Text {
    guard let profile = post.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.short(post.author))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .headline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// The opened post's content warning, over its text and media until the tap.
private struct PostDetailCover: View {
  let warning: String
  let reveal: () -> Void
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.contentWarningHeight

  var body: some View {
    Button(action: reveal) {
      VStack(spacing: 4) {
        Label(warning.isEmpty ? "Content warning" : "Content warning: \(warning)", systemImage: "eye.slash")
          .font(.subheadline)
        Text("Show").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
      }
      .padding(10)
      .frame(maxWidth: .infinity, minHeight: height)
      .background(Color.gray.opacity(0.15), in: .rect(cornerRadius: 8))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("post.reveal")
  }
}

/// Reply, repost, react, zap and share. They do nothing yet: the app only reads.
private struct PostDetailActionBar: View {
  private static let actions: [(label: LocalizedStringKey, symbol: String)] = [
    ("Reply", "bubble.left"), ("Repost", "arrow.2.squarepath"), ("React", "heart"), ("Zap", "bolt"),
    ("Share", "square.and.arrow.up"),
  ]

  var body: some View {
    HStack(spacing: 0) {
      ForEach(Self.actions, id: \.symbol) { action in
        Button {
        } label: {
          Image(systemName: action.symbol)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel(action.label)
      }
    }
  }
}

/// Between the post and its replies, one line whatever it says: that relays are asked, or that there are none.
struct PostRepliesHeader: View {
  let asking: Bool
  let unanswered: Bool
  let isEmpty: Bool
  @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 40

  var body: some View {
    HStack(spacing: 8) {
      text
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      if asking { ProgressView().controlSize(.small) }
      Spacer(minLength: 0)
    }
    .font(.subheadline.weight(.semibold))
    .foregroundStyle(.secondary)
    .padding(.horizontal, 16)
    .frame(height: height)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("post.replies")
  }

  private var text: Text {
    if !isEmpty { return Text("Replies") }
    if asking { return Text("Looking for replies") }
    return unanswered ? Text("No replies found. Some relays did not answer.") : Text("No replies yet")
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
    case .notFound: Text("This post could not be found")
    case .failed: Text("This post could not be loaded. Pull down to try again.")
    case .deleted: Text("This post was deleted")
    case .unsupported(let kind): Text("This kind of post cannot be shown yet (kind \(kind))")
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

/// A thin line for each level a reply is nested, at its leading edge and as tall as its row.
struct PostReplyIndent: View {
  let depth: Int

  var body: some View {
    if depth > 0 {
      HStack(spacing: 0) {
        ForEach(0..<depth, id: \.self) { _ in
          Rectangle().fill(Color.gray.opacity(0.3)).frame(width: 2).frame(width: 14, alignment: .leading)
        }
      }
    }
  }
}

/// The line that joins the avatars of a chain of posts, drawn behind a row: from its top to the avatar, and from the
/// avatar to its bottom.
struct PostThreadLine: View {
  let above: Bool
  let below: Bool
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize

  var body: some View {
    VStack(spacing: 0) {
      Rectangle().fill(above ? Color.gray.opacity(0.3) : .clear).frame(width: 2, height: 8)
      Color.clear.frame(width: 2, height: avatar + 8)
      Rectangle().fill(below ? Color.gray.opacity(0.3) : .clear).frame(width: 2)
    }
    .frame(width: avatar)
    .accessibilityHidden(true)
  }
}
