import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// A home post's row (decision 0002, M2b-6b layout policy, "Resolvers", "Content-sized rows" and "Reposts"): a note's
/// block (`HomePostBlock`), or a repost's strip above the block of the note it reposts, or above a placeholder of a fixed
/// height until that note is stored (`HomeRepostPlaceholder`). The note's arrival, and its deletion after it showed, are
/// declared height changes of the row (`HomeRowLayout.repost`).
struct HomePostRowContent: View {
  let post: HomePost

  var body: some View {
    if case .repost(_, let targetAuthor, let target) = post.body {
      VStack(alignment: .leading, spacing: TimelineLayoutPolicy.repostStripSpacing) {
        HomeRepostStrip(post: post)
        if let target {
          HomePostBlock(post: target)
        } else {
          HomeRepostPlaceholder(
            content: .repost(post, targetAuthor: targetAuthor, mobileData: ResolverDisplay.shared.mobileData))
        }
      }
    } else {
      HomePostBlock(post: post)
    }
  }
}

/// A note's block (decision 0002, M2b-6b layout policy, "Resolvers" and "Content-sized rows"), a note's row or the note a
/// repost draws. What has a fixed size from the first frame: the avatar and the name line with its NIP-05 badge slot (a
/// stored profile, a verdict or a loaded picture later changes what they draw, never their size), the content-warning
/// cover and the quote card. The media frame is sized from `imeta dim`, else a single picture's loaded size, else a fixed
/// aspect (`HomeMediaView`; a loaded picture is cropped into its box), and the link card to its page's preview
/// (`HomeLinkCard`): a change of either is a declared height change of the row. The text is measured once, at first
/// layout, clamped to `postLineLimit` lines, and never changes: its custom emoji are glyphs of one fixed size, loaded or
/// not.
///
/// The avatar and the name line are buttons that open the author's profile; the text has none (decision 0002,
/// "Profiles").
struct HomePostBlock: View {
  let post: HomePost
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.mobileData
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    HStack(alignment: .top, spacing: 10) {
      HomeAvatar(author: post.author, profile: post.profile, waiting: waiting)
      VStack(alignment: .leading, spacing: 6) {
        Button {
          actions.openAuthor(post.author)
        } label: {
          // The whole line takes the tap: a plain button's label takes it only where it draws, so a tap between the
          // name and the time went to the cell.
          HomeNameLine(
            author: post.author, profile: post.profile, verified: post.resolved.nip05 == .verified,
            createdAt: post.createdAt
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("row.name")
        HomePostBody(post: post)
      }
    }
  }
}

/// The author's avatar, a button of a fixed circle: the loaded picture cropped into it, else a placeholder of the same
/// size. A tap opens the author's profile; in mobile data mode, while `waiting` has pictures (R7: the cache alone
/// serves them before a tap), the circle shows a load icon and a tap loads them instead (the avatar, the name's
/// emoji and the post text's emoji). The icon is an overlay, so the circle keeps its size. A corner badge button on
/// the circle would leave both targets smaller than the touch target guideline.
struct HomeAvatar: View {
  let author: PublicKey
  let profile: HomeProfile?
  var waiting: [ResolveJob] = []
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = profile?.picture.flatMap { display.image($0, .avatar) }
    Button {
      if waiting.isEmpty {
        actions.openAuthor(author)
      } else {
        for job in waiting { actions.perform(.load(job)) }
      }
    } label: {
      Circle()
        .fill(profile != nil ? TimelineAuthorIdentity.publicKey(author).placeholderColor : Color.gray.opacity(0.25))
        .overlay {
          if let picture {
            Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
          }
        }
        .overlay {
          if !waiting.isEmpty {
            Image(systemName: "arrow.down.circle").font(.footnote).foregroundStyle(.secondary)
          }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(waiting.isEmpty ? "Open profile" : "Load picture")
    .accessibilityIdentifier(waiting.isEmpty ? "row.avatar" : "row.avatar.load")
  }
}

/// A row's time, relative to now, on one line at the end of a line of a fixed height (the name line, a repost's strip):
/// a newer text as time passes or a longer one never changes the line's height, and the text before it truncates first.
struct HomeRowTime: View {
  let createdAt: Int64

  var body: some View {
    Self.text(createdAt)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .layoutPriority(1)
  }

  /// The time as the row shows it, also for an accessibility value.
  static func text(_ createdAt: Int64) -> Text {
    Text(Date(timeIntervalSince1970: TimeInterval(createdAt)), format: .relative(presentation: .numeric))
  }
}

/// The fixed-height name line: the stored profile's name (its custom emoji as fixed glyphs), else the short key; the
/// NIP-05 badge in a slot of a fixed width, empty until the address is verified; the time.
private struct HomeNameLine: View {
  let author: PublicKey
  let profile: HomeProfile?
  let verified: Bool
  let createdAt: Int64
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.nameLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var badgeWidth = TimelineLayoutPolicy.nip05SlotWidth
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    HStack(spacing: 4) {
      name
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
      ZStack {
        if verified {
          Image(systemName: "checkmark.seal.fill").font(.footnote).foregroundStyle(.tint)
            .accessibilityLabel("Verified address")
        }
      }
      .frame(width: badgeWidth)
      Spacer(minLength: 4)
      HomeRowTime(createdAt: createdAt)
    }
    .frame(height: height)
  }

  private var name: Text {
    guard let profile, let shown = profile.name else { return Text(verbatim: HomeKeyLabel.short(author)) }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .subheadline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

private struct HomePostBody: View {
  let post: HomePost
  @ScaledMetric(relativeTo: .body) private var coverHeight = TimelineLayoutPolicy.contentWarningHeight
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch post.body {
      case .repost:
        // A repost's row draws its strip and the note it reposts (`HomePostRowContent`), never a body of its own.
        EmptyView()
      case .text, .media:
        if let warning = post.contentWarning {
          RoundedRectangle(cornerRadius: 8)
            .fill(Color.gray.opacity(0.15))
            .frame(height: coverHeight)
            .overlay {
              Label(warning.isEmpty ? "Content warning" : "Content warning: \(warning)", systemImage: "eye.slash")
                .font(.footnote)
                .lineLimit(1)
            }
        } else {
          content
        }
      }
    }
  }

  @ViewBuilder private var content: some View {
    if !post.text.isEmpty {
      // In mobile data mode the avatar's load button loads the text's emoji too: the emoji are glyphs inside one
      // `Text`, which has no per-glyph button, a clear button over the text would take every tap on it, and a visible
      // one beside it would need room the row does not reserve.
      let display = ResolverDisplay.shared
      HomeRichText.text(HomeEmojiText.runs(post.text, emoji: post.emoji), style: .body, size: dynamicTypeSize) {
        display.image($0, .emoji)
      }
      .font(.body)
      .lineLimit(TimelineLayoutPolicy.postLineLimit)
      .fixedSize(horizontal: false, vertical: true)
    }
    if case .media(let media) = post.body {
      HomeMediaView(post: post, media: media)
    }
    if let link = post.link {
      HomeLinkCard(url: link, post: post)
    }
    if let card = HomeNoteCardContent.card(of: post, display: ResolverDisplay.shared) {
      HomeNoteCard(content: card)
    }
  }
}

/// The link card (decision 0002, "Content-sized rows"), sized to what its page names (`HomeLinkCardLayout`): the host
/// and the URL until the page is read, and when it names nothing or cannot be read; the host, title and description
/// (two lines each at most); with a picture the page names, the picture on top at its aspect (the page's stated size,
/// else the default until the picture loaded, then the picture's own), cropped into that box. The row's layout, not the
/// picture cache, sizes it, so a picture evicted or loaded later changes no height; a change of layout is a declared
/// height change of the row. In mobile data mode a page not read yet waits for a tap on the card's button, and a
/// picture not in the cache for a tap on the picture's (R7).
private struct HomeLinkCard: View {
  let url: String
  let post: HomePost
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let layout = HomeTimelineSource.layout(of: post).link ?? .plain
    VStack(alignment: .leading, spacing: 0) {
      if case .large(let aspect, _, _) = layout, let image = post.resolved.linkPreview?.image {
        HomeLinkPicture(url: image, aspect: aspect)
      }
      HStack(alignment: .top, spacing: 0) {
        lines(layout)
          .frame(maxWidth: .infinity, alignment: .leading)
        if layout == .plain {
          // Reserved in the plain card's every state, so its URL keeps its width whether the button shows or not.
          ZStack(alignment: .top) {
            if ResolverDisplay.shared.mobileData, !post.resolved.linkRead, HomeTimelineSource.isLoadable(url) {
              Button {
                actions.perform(.load(.preview(url)))
              } label: {
                Image(systemName: "arrow.down.circle").accessibilityLabel("Load preview")
              }
              .buttonStyle(.borderless)
            }
          }
          .frame(width: slotWidth)
        }
      }
      .padding(10)
    }
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
  }

  @ViewBuilder private func lines(_ layout: HomeLinkCardLayout) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: URL(string: url)?.host() ?? url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      switch layout {
      case .plain:
        Text(verbatim: url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
      case .compact(let title, let description), .large(_, let title, let description):
        if let title {
          Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let description {
          Text(verbatim: description).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

/// A link card's picture at the card's width and `aspect` (hundredths), cropped into that box; in mobile data mode,
/// while it is not in the cache, a button over it loads it (R7), an overlay, so the box keeps its size.
private struct HomeLinkPicture: View {
  let url: String
  let aspect: Int
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = display.image(url, .preview)
    Rectangle()
      .fill(Color.gray.opacity(0.2))
      .aspectRatio(CGFloat(aspect) / 100, contentMode: .fit)
      .frame(maxWidth: .infinity)
      .overlay {
        if let picture { Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill() }
      }
      .clipped()
      .overlay {
        if display.mobileData, picture == nil, HomeTimelineSource.isLoadable(url) {
          Button {
            actions.perform(.load(.image(url, .preview)))
          } label: {
            Label("Load", systemImage: "arrow.down.circle").font(.footnote).lineLimit(1)
          }
          .buttonStyle(.bordered)
        }
      }
  }
}

/// The fixed-height card of a quoted or reposted note (decision 0002, "Resolvers"): it draws `HomeNoteCardContent`.
/// Every state draws in an overlay of the same frame, clipped to it, so a change of state never changes the row's
/// height. A trailing slot of a fixed width is reserved in every state: in mobile data mode a card left not found or
/// failed shows its load button there (R7: the lookup asked only the open sessions), and the text keeps the same width,
/// and so the same line breaks, in every state.
struct HomeNoteCard: View {
  let content: HomeNoteCardContent
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteCardHeight
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    RoundedRectangle(cornerRadius: 8)
      .stroke(Color.gray.opacity(0.3))
      .frame(height: height)
      .overlay(alignment: .topLeading) {
        HStack(alignment: .top, spacing: 0) {
          VStack(alignment: .leading, spacing: 4) {
            if let title = content.title {
              Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(1)
            }
            if let text = content.text {
              Text(verbatim: text).font(.footnote).lineLimit(4)
            } else {
              Label(content.status.text, systemImage: content.status.symbol)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          ZStack(alignment: .top) {
            if content.load != nil {
              Button {
                HomeNoteCardContent.tapLoad(content, actions: actions)
              } label: {
                Image(systemName: "arrow.down.circle").accessibilityLabel("Load note")
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("row.card.load")
            }
          }
          .frame(width: slotWidth)
        }
        .padding(10)
      }
      .clipped()
  }
}
