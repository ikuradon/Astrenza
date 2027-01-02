import AstrenzaDesign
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
/// (`HomeMutedRow`); one muted after it showed dims at the height it has. In Mentions what people did with one post is a
/// row (`HomeActivityRow`). A profile's pinned post is drawn as a reposted one, between "Pinned" and the way to the
/// others. Under "Nothing but text" all of it is words (`PlainPost`).
struct HomePostRowContent: View {
  let post: HomePost
  @Environment(\.rowLook) private var look

  var body: some View {
    if look.isPlain {
      PlainPost(post: post)
    } else if post.mute.isOneLine {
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
          HomePostBlock(post: target, row: post.id).environment(\.repostMoment, post.repostMoment)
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
/// repost draws. What has a fixed size from the first frame: the avatar and the two name lines (a stored profile, an
/// address's check, the time or a loaded picture later changes what they draw, never their size) and the
/// content-warning cover. The media frame is sized from `imeta dim`, else a single picture's loaded size, else a fixed
/// aspect (`HomeMediaView`; a loaded picture is cropped into its box), the link card to its page's preview
/// (`HomeLinkCard`) and the quote card to its note (`HomeQuoteCard`), and the text changes when the name of a person it
/// mentions arrives: a change of any is a declared height change of the row. Its custom emoji are glyphs of one fixed
/// size, loaded or not.
///
/// The avatar and the name lines are buttons that open the author's profile, the text one that opens the post
/// (`HomePostText`), and so do the empty places of the block: a picture without a text has no other way to its detail.
struct HomePostBlock: View {
  let post: HomePost
  /// The row the block is in: the post's own, or the repost that draws it.
  let row: EventID
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.picturesWait
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    HStack(alignment: .top, spacing: 10) {
      HomeAvatar(
        author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, waiting: waiting,
        verdict: post.resolved.nip05)
      VStack(alignment: .leading, spacing: look.partSpacing) {
        Button {
          actions.openAuthor(post.author)
        } label: {
          // The whole line takes the tap: a plain button's label takes it only where it draws, so a tap between the
          // name and the time went to the cell.
          HomeNameLines(post: post).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("row.name")
        .spokenMenu(of: post, in: row)
        .overlayPreferenceValue(NotSentPlace.self) { PostNotSentButton(post: post, place: $0) }
        ReplyingToLine(answered: post.answered)
        HomePostBody(post: post, row: row)
        if look.buttons == .shown { HomeActionBar(post: post, row: row) }
      }
    }
    .background {
      HomeOpensNote(name: post.name, hasText: post.hasWords && !post.isCovered).spokenMenu(of: post, in: row)
    }
  }
}

/// A button behind a post, or behind a quote card's note, that opens it: what is drawn over it keeps its own taps, the
/// disabled action buttons included.
struct HomeOpensNote: View {
  let name: PostName
  /// Its text opens it already: VoiceOver then needs no second button.
  let hasText: Bool
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.openNote(name)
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
  /// For the card of a long press.
  let verdict: NIP05Verdict?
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
      .contentShape(.avatar)
    }
    .buttonStyle(.plain)
    .pressed(.person(PressedPerson(key: author, profile: profile, verdict: verdict)))
    .accessibilityLabel(waiting.isEmpty ? "Open profile" : "Load picture")
    .accessibilityIdentifier(waiting.isEmpty ? "row.avatar" : "row.avatar.load")
  }
}

/// What a post says under its author's name: the text, with the quote card where words follow it, the media, the link
/// card and any other quote, or the cover of its content warning.
struct HomePostBody: View {
  let post: HomePost
  let row: EventID
  /// The opened post of a detail (`PostDetailOpenedPost`): its text shows in full. It has no cards here.
  var isOpened = false
  @ScaledMetric(relativeTo: .body) private var coverHeight = TimelineLayoutPolicy.contentWarningHeight
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look
  @Environment(\.postLines) private var lines

  var body: some View {
    VStack(alignment: .leading, spacing: look.bodySpacing) {
      switch post.body {
      case .repost, .activity:
        // Their rows draw who it was and the note it is about (`HomePostRowContent`), never a body of their own.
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
      RoundedRectangle(cornerRadius: Corner.card)
        .fill(.surface)
        .frame(height: coverHeight)
        .overlay {
          VStack(spacing: 4) {
            Label(warning.isEmpty ? "Content warning" : "Content warning: \(warning)", systemImage: "eye.slash")
              .foregroundStyle(.textSecondary)
              // The reason is what somebody decides by.
              .lineLimit(2)
              .multilineTextAlignment(.center)
            Text("Show").fontWeight(.semibold).foregroundStyle(.tint).lineLimit(1)
          }
          .font(.role(.detail))
          .padding(.horizontal, 12)
        }
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("row.reveal")
  }

  @ViewBuilder private var content: some View {
    if let warning = post.contentWarning { OpenWarningLine(warning: warning, isWhole: isOpened) }
    if post.quoteStandsInText {
      HomeTextAroundQuote(post: post, row: row)
    } else if post.hasWords {
      // The opened post's: whole, and larger.
      HomePostText(
        post: post, length: isOpened ? .full : .folded(lines: lines),
        style: isOpened ? .title3 : .body, font: .role(isOpened ? .openedText : .postText)
      )
      .accessibilityIdentifier("row.text")
      .spokenMenu(of: post, in: row)
    }
    if case .media(let media) = post.body {
      HomeMediaView(post: post, media: media, row: row)
    }
    if let link = post.link {
      HomeLinkCard(url: link, post: post)
    }
    if post.quote != nil, !post.quoteStandsInText {
      HomeQuoteCard(post: post, row: row)
    }
  }
}

/// The link card (decision 0002, "Content-sized rows"), sized to what its page names (`HomeLinkCardLayout`): the host
/// and the URL until the page is read, and when it names nothing or cannot be read; the host, title and description
/// (two lines each at most); with a picture the page names, the picture on top at its aspect (the page's stated size,
/// else the default until the picture loaded, then the picture's own), cropped into that box. The row's layout, not the
/// picture cache, sizes it, so a picture evicted or loaded later changes no height; a change of layout is a declared
/// height change of the row. A tap opens the page (`WebLinks`). In mobile data mode a page not read yet waits for a tap
/// on the card's load button, and a picture not in the cache for a tap on the picture's (R7), through the user's preview
/// server only those that failed: siblings of the buttons that open the page, none nested.
struct HomeLinkCard: View {
  let url: String
  let post: HomePost
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let layout = HomeTimelineSource.layout(of: post).link ?? .plain
    let isComing = !post.resolved.linkRead && ResolverDisplay.shared.isComing(page: url)
    Card {
      parts(layout, isComing: isComing)
    }
    .pressed(.link(url))
  }

  private func parts(_ layout: HomeLinkCardLayout, isComing: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if case .large(let aspect, _, _) = layout, let image = post.resolved.linkPreview?.image {
        HomeLinkPicture(url: image, aspect: aspect, post: post, open: open)
      }
      HStack(alignment: .top, spacing: 0) {
        Button(action: open) {
          lines(layout)
            .padding(layout == .plain ? [.leading, .vertical] : .all, Space.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isComing ? Text("Loading") : Text(verbatim: ""))
        .accessibilityHint("Opens the page")
        .accessibilityIdentifier("row.link")
        if layout == .plain {
          // Reserved in the plain card's every state, so its URL keeps its width whether the button shows or not.
          ZStack(alignment: .top) {
            if !post.resolved.linkRead, ResolverDisplay.shared.waitsForTap(page: url) {
              LoadSign(Text("Load preview")) { actions.perform(.load(.preview(url))) }
            }
          }
          .frame(width: slotWidth)
          .padding([.top, .trailing], Space.card)
        }
      }
      .overlay(alignment: .trailing) {
        if layout == .plain {
          ComingPage(isComing: isComing).frame(width: slotWidth).padding(.trailing, Space.card).id(url)
        }
      }
    }
  }

  /// Only a web address is opened, as in the text.
  private func open() {
    if let page = TextLink.page(at: url) { actions.openWeb(page) }
  }

  /// The day an article is from, behind the host: where both do not fit, the host is what has to be read.
  private var published: String? {
    post.resolved.linkPreview?.published.map { Date(written: $0).formatted(date: .abbreviated, time: .omitted) }
  }

  @ViewBuilder private func lines(_ layout: HomeLinkCardLayout) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: ([URL(string: url)?.host() ?? url] + [published].compactMap(\.self)).joined(separator: " · "))
        .font(.role(.note)).foregroundStyle(.textSecondary).lineLimit(1)
      switch layout {
      case .plain:
        Text(verbatim: url).font(.role(.detail)).foregroundStyle(.textSecondary).lineLimit(1)
      case .compact(let title, let description), .large(_, let title, let description):
        if let title {
          Text(verbatim: title).font(.role(.detailStrong)).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let description {
          Text(verbatim: description).font(.role(.detail)).foregroundStyle(.textSecondary).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}
