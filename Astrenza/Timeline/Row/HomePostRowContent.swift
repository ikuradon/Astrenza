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
/// declared height changes of the row (`HomeRowLayout.repost`). A post that is muted or looks like spam is one line
/// (`HomeMutedRow`); one muted after it showed dims at the height it has. In Mentions a reaction and a repost have a row
/// of their own (`HomeActivityRow`). A profile's pinned post is drawn as a reposted one, between "Pinned" and the way
/// to the others.
struct HomePostRowContent: View {
  let post: HomePost

  var body: some View {
    if post.mute.isOneLine {
      HomeMutedRow(row: post.id, mute: post.mute)
    } else {
      content.opacity(post.mute == .dimmed ? 0.35 : 1)
    }
  }

  @ViewBuilder private var content: some View {
    if let activity = post.activity {
      HomeActivityRow(post: post, activity: activity)
    } else if case .repost(_, let targetAuthor, let target) = post.body {
      VStack(alignment: .leading, spacing: TimelineLayoutPolicy.repostStripSpacing) {
        if post.morePins == nil { HomeRepostStrip(post: post) } else { HomePinnedStrip() }
        if let target {
          HomePostBlock(post: target, row: post.id)
        } else {
          HomeRepostPlaceholder(
            content: .repost(
              post, targetAuthor: targetAuthor, mobileData: ResolverDisplay.shared.mobileData,
              ownRelaysOnly: ResolverDisplay.shared.ownRelaysOnly))
        }
        if let more = post.morePins, more > 0 { HomeMorePins(count: more) }
      }
    } else {
      HomePostBlock(post: post, row: post.id)
    }
  }
}

/// A note's block (decision 0002, M2b-6b layout policy, "Resolvers" and "Content-sized rows"), a note's row or the note a
/// repost draws. What has a fixed size from the first frame: the avatar and the name line with its NIP-05 badge slot (a
/// stored profile, a verdict or a loaded picture later changes what they draw, never their size) and the
/// content-warning cover. The media frame is sized from `imeta dim`, else a single picture's loaded size, else a fixed
/// aspect (`HomeMediaView`; a loaded picture is cropped into its box), the link card to its page's preview
/// (`HomeLinkCard`) and the quote card to its note (`HomeQuoteCard`), and the text changes when the name of a person it
/// mentions arrives: a change of any is a declared height change of the row. Its custom emoji are glyphs of one fixed
/// size, loaded or not.
///
/// The avatar and the name line are buttons that open the author's profile, the text one that opens the post
/// (`HomePostText`), and so do the empty places of the block: a picture without a text has no other way to its detail.
struct HomePostBlock: View {
  let post: HomePost
  /// The row the block is in: the post's own, or the repost that draws it.
  let row: EventID
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.picturesWait
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    HStack(alignment: .top, spacing: 10) {
      HomeAvatar(
        author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, waiting: waiting)
      VStack(alignment: .leading, spacing: 6) {
        Button {
          actions.openAuthor(post.author)
        } label: {
          // The whole line takes the tap: a plain button's label takes it only where it draws, so a tap between the
          // name and the time went to the cell.
          HomeNameLine(
            author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady,
            verified: post.resolved.nip05 == .verified, createdAt: post.createdAt
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("row.name")
        HomePostBody(post: post, row: row)
        HomeActionBar(post: post.id, author: post.author)
      }
    }
    .background { HomeOpensNote(id: post.id, hasText: !post.runs.isEmpty && !post.isCovered) }
  }
}

/// A button behind a post, or behind a quote card's note, that opens it: what is drawn over it keeps its own taps, the
/// disabled action buttons included.
struct HomeOpensNote: View {
  let id: EventID
  /// Its text opens it already: VoiceOver then needs no second button.
  let hasText: Bool
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.openNote(id)
    } label: {
      Color.clear.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Open post")
    .accessibilityHidden(hasText)
    .accessibilityIdentifier("row.open")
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
  /// See `HomeAvatarCircle.picturesReady`.
  let picturesReady: Int
  var waiting: [ResolveJob] = []
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      if waiting.isEmpty {
        actions.openAuthor(author)
      } else {
        for job in waiting { actions.perform(.load(job)) }
      }
    } label: {
      HomeAvatarCircle(
        author: author, profile: profile, picturesReady: picturesReady, size: size, waiting: !waiting.isEmpty
      )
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
    let date = Date(timeIntervalSince1970: TimeInterval(createdAt))
    let now = Date.now
    // What was written this second would read "in 0s".
    return Text(
      0..<1 ~= now.timeIntervalSince(date) ? now.addingTimeInterval(-1) : date,
      format: .relative(presentation: .numeric, unitsStyle: .narrow))
  }
}

/// The fixed-height name line: the stored profile's name (its custom emoji as fixed glyphs), else the short key; the
/// NIP-05 badge in a slot of a fixed width, empty until the address is verified; the time.
struct HomeNameLine: View {
  let author: PublicKey
  let profile: HomeProfile?
  /// See `HomeAvatarCircle.picturesReady`: the name draws its custom emoji.
  let picturesReady: Int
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

/// What a post says under its author's name: the text, the media, the link card and the quote, or the cover of its
/// content warning.
struct HomePostBody: View {
  let post: HomePost
  let row: EventID
  /// The opened post of a detail (`PostDetailOpenedPost`): its text shows in full.
  var isOpened = false
  @ScaledMetric(relativeTo: .body) private var coverHeight = TimelineLayoutPolicy.contentWarningHeight
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch post.body {
      case .repost, .activity:
        // Their rows draw a strip or a sign and the note it is about (`HomePostRowContent`), never a body of their own.
        EmptyView()
      case .text, .media:
        if post.isCovered {
          cover(post.contentWarning ?? "")
        } else {
          content
        }
      }
    }
  }

  /// The content warning's cover: a tap reveals what it covers, a declared height change of the row.
  private func cover(_ warning: String) -> some View {
    Button {
      actions.perform(.revealPost(row))
    } label: {
      RoundedRectangle(cornerRadius: 12)
        .fill(Color(uiColor: .secondarySystemBackground))
        .frame(height: coverHeight)
        .overlay {
          VStack(spacing: 4) {
            Label(warning.isEmpty ? "Content warning" : "Content warning: \(warning)", systemImage: "eye.slash")
              .foregroundStyle(.secondary)
            Text("Show").fontWeight(.semibold).foregroundStyle(.tint)
          }
          .font(.footnote)
          .lineLimit(1)
          .padding(.horizontal, 12)
        }
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("row.reveal")
  }

  @ViewBuilder private var content: some View {
    if !post.runs.isEmpty {
      // The opened post's: whole, and larger.
      HomePostText(
        post: post, length: isOpened ? .full : .folded(lines: TimelineLayoutPolicy.postLineLimit),
        style: isOpened ? .title3 : .body, font: isOpened ? .title3 : .body
      )
      .accessibilityIdentifier("row.text")
    }
    if case .media(let media) = post.body {
      HomeMediaView(post: post, media: media)
    }
    if let link = post.link {
      HomeLinkCard(url: link, post: post)
    }
    if post.quote != nil {
      HomeQuoteCard(post: post, row: row)
    }
  }
}

/// The link card (decision 0002, "Content-sized rows"), sized to what its page names (`HomeLinkCardLayout`): the host
/// and the URL until the page is read, and when it names nothing or cannot be read; the host, title and description
/// (two lines each at most); with a picture the page names, the picture on top at its aspect (the page's stated size,
/// else the default until the picture loaded, then the picture's own), cropped into that box. The row's layout, not the
/// picture cache, sizes it, so a picture evicted or loaded later changes no height; a change of layout is a declared
/// height change of the row. A tap opens the page in the browser. In mobile data mode a page not read yet waits for a tap
/// on the card's load button, and a picture not in the cache for a tap on the picture's (R7), through the user's picture
/// server only those that failed: siblings of the buttons that open the page, none nested.
private struct HomeLinkCard: View {
  let url: String
  let post: HomePost
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.openURL) private var openURL

  var body: some View {
    let layout = HomeTimelineSource.layout(of: post).link ?? .plain
    VStack(alignment: .leading, spacing: 0) {
      if case .large(let aspect, _, _) = layout, let image = post.resolved.linkPreview?.image {
        HomeLinkPicture(
          url: image, aspect: aspect, picturesReady: post.resolved.picturesReady, open: open)
      }
      HStack(alignment: .top, spacing: 0) {
        Button(action: open) {
          lines(layout)
            .padding(layout == .plain ? [.leading, .vertical] : .all, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the browser")
        .accessibilityIdentifier("row.link")
        if layout == .plain {
          // Reserved in the plain card's every state, so its URL keeps its width whether the button shows or not.
          ZStack(alignment: .top) {
            if !post.resolved.linkRead, ResolverDisplay.shared.waitsForTap(page: url) {
              Button {
                actions.perform(.load(.preview(url)))
              } label: {
                Image(systemName: "arrow.down.circle").accessibilityLabel("Load preview")
              }
              .buttonStyle(.borderless)
            }
          }
          .frame(width: slotWidth)
          .padding([.top, .trailing], 10)
        }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
  }

  /// Only a web address leaves the app, as in the text (`HomeTextLink`).
  private func open() {
    if let url = URL(string: url), case .web(let page) = HomeTextLink(url) { openURL(page) }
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

/// A link card's picture at the card's width and `aspect` (hundredths), cropped into that box; while it waits for a tap,
/// a button over it loads it (R7), an overlay, so the box keeps its size.
private struct HomeLinkPicture: View {
  let url: String
  let aspect: Int
  /// See `HomeAvatarCircle.picturesReady`.
  let picturesReady: Int
  let open: () -> Void
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = display.image(url, .preview)
    Button(action: open) {
      Rectangle()
        .fill(Color.gray.opacity(0.2))
        .aspectRatio(CGFloat(aspect) / 100, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay {
          if let picture { Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill() }
        }
        .clipped()
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // The card's lines are the same button for VoiceOver.
    .accessibilityHidden(true)
    .overlay {
      if display.waitsForTap(url, .preview), HomeTimelineSource.isLoadable(url) {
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
