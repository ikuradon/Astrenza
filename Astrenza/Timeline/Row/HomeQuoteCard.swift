import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources

/// A quote card (decision 0002, "Quote cards"), sized to the note it draws (`HomeQuoteLayout`): a bordered card at the
/// column's width, its form from the row's layout, never from the picture cache.
/// - The small card, one status line of a fixed height (loading, not found, couldn't load, deleted, muted, an
///   unsupported kind) beside the slot of mobile data mode's load button, reserved in every state: a change between them draws
///   inside the same size.
/// - The note: its author line of a fixed height (a mini avatar, the name, the `@handle` and the note's time; the handle
///   truncates first, then the name), its text up to `quoteLineLimit` lines then an ellipsis (measured once, its emoji
///   glyphs of one fixed size), its media at the card's width under the normal post's rules, and the one fixed line of
///   its own quote, which is never looked up.
/// - The note's content warning: the author line and one fixed line with the warning and "Show"; the tap reveals the
///   note in this row, a declared height change of the row (`TimelineRowAction.revealQuote`).
/// - A note muted while the card drew it: the card keeps its size, with "Muted" in place of what it drew.
///
/// The note's arrival, its deletion after it showed, its picture's learned size and the reveal change the row's layout,
/// declared; a profile, a loaded picture or the time passing changes what the card draws, never its size. Plain
/// buttons, siblings, none nested: the author line opens the author's profile, the text, the quote line and the empty
/// places of the card open the note's detail (`TimelineRowActions.openNote`), a picture the viewer.
struct HomeQuoteCard: View {
  /// The post whose quote card this is: a row's note, or the note a repost draws.
  let post: HomePost
  /// The row the card is in (the post's own, or the repost's): the reveal applies to it.
  let row: EventID
  @ScaledMetric(relativeTo: .footnote) private var padding = TimelineLayoutPolicy.quoteCardPadding
  @ScaledMetric(relativeTo: .footnote) private var spacing = TimelineLayoutPolicy.quoteCardSpacing

  var body: some View {
    let isHidden = post.card?.isDimmed == true
    VStack(alignment: .leading, spacing: 0) {
      if let quoted = post.quotedPost, let card = post.card {
        let covered = quoted.isCovered(revealed: card.revealed)
        HomeQuoteAuthorLine(post: quoted, drawsText: !covered)
        if covered {
          HomeQuoteCover(warning: quoted.contentWarning ?? "", row: row)
            .padding(.top, spacing)
        } else {
          HomeQuoteNote(post: quoted, row: row)
        }
      } else if let content = HomeNoteCardContent.card(of: post, display: ResolverDisplay.shared) {
        HomeQuoteSmallCard(content: content)
      }
    }
    .opacity(isHidden ? 0 : 1)
    .allowsHitTesting(!isHidden)
    .accessibilityHidden(isHidden)
    .overlay {
      if isHidden {
        Label("Muted", systemImage: "speaker.slash").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .padding(padding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if let quoted = post.quotedPost, !isHidden { HomeOpensNote(name: quoted.name, hasText: quoted.hasWords) }
    }
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("row.quote")
  }
}

/// The quoted note's author line, one line of a fixed height: the mini avatar, the name (its custom emoji as fixed
/// glyphs, else the short key), the `@handle` and the note's time, which never truncates. One button: it opens the
/// author's profile; in mobile data mode, while the author's pictures or the text's emoji wait (R7: the cache alone
/// serves them before a tap), the avatar shows a load icon and a tap loads them instead.
private struct HomeQuoteAuthorLine: View {
  let post: HomePost
  /// The card draws the note's text (no content warning covers it): the avatar's tap loads its emoji too.
  let drawsText: Bool
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteAuthorLineHeight
  @ScaledMetric(relativeTo: .footnote) private var avatarSize = TimelineLayoutPolicy.quoteAvatarSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.picturesWait
      ? HomeQuoteCard.waitingForAvatarTap(post, drawsText: drawsText, ready: { display.image($0, $1) != nil }) : []
    Button {
      if waiting.isEmpty {
        actions.openAuthor(post.author)
      } else {
        for job in waiting { actions.perform(.load(job)) }
      }
    } label: {
      HStack(spacing: 4) {
        HomeAvatarCircle(
          author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, size: avatarSize,
          waiting: !waiting.isEmpty)
        name
          .font(.footnote.weight(.semibold))
          .lineLimit(1)
          .layoutPriority(0.5)
        if let handle = post.profile?.handle {
          Text(verbatim: "@\(handle)")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if post.isProtected { ProtectedMark() }
        HomeRowTime(createdAt: post.createdAt)
      }
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(waiting.isEmpty ? "Open the quoted author's profile" : "Load picture")
    .accessibilityValue(HomeRowTime.text(post.createdAt))
    .accessibilityIdentifier(waiting.isEmpty ? "row.quote.author" : "row.quote.author.load")
  }

  private var name: Text {
    guard let profile = post.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.short(post.author))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .footnote, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// The quoted note under its author line: its text, its media and the line of its own quote.
private struct HomeQuoteNote: View {
  let post: HomePost
  /// The row the card is in.
  let row: EventID
  @ScaledMetric(relativeTo: .footnote) private var spacing = TimelineLayoutPolicy.quoteCardSpacing
  @ScaledMetric(relativeTo: .footnote) private var mediaSpacing = TimelineLayoutPolicy.quoteMediaSpacing
  @ScaledMetric(relativeTo: .footnote) private var nestedHeight = TimelineLayoutPolicy.quoteNestedLineHeight
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    if let warning = post.contentWarning { OpenWarningLine(warning: warning).padding(.top, spacing) }
    if post.hasWords {
      HomePostText(
        post: post, length: .cut(lines: TimelineLayoutPolicy.quoteLineLimit), style: .subheadline, font: .subheadline
      )
      .accessibilityIdentifier("row.quote.note")
      .padding(.top, spacing)
    }
    if case .media(let media) = post.body, let layout = post.drawnMediaLayout {
      HomeMediaView(post: post, media: media, row: row, layout: layout)
        .padding(.top, mediaSpacing)
    }
    if let quote = post.quote {
      Button {
        actions.openNote(post.name)
      } label: {
        Label(quote.address == nil ? "Quotes another post" : "Quotes an article", systemImage: "quote.opening")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: nestedHeight)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("row.quote.nested")
      .padding(.top, spacing)
    }
  }
}

/// The quoted note's content warning: one line of a fixed height with the warning (its reason, which may be empty) and
/// "Show", one button over the whole line that reveals the note in this row.
private struct HomeQuoteCover: View {
  let warning: String
  let row: EventID
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteCoverLineHeight
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.perform(.revealQuote(row))
    } label: {
      HStack(spacing: 4) {
        Label(warning.isEmpty ? "Content warning" : "Content warning: \(warning)", systemImage: "eye.slash")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text("Show")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tint)
          .lineLimit(1)
          .layoutPriority(1)
      }
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Show the quoted post")
    .accessibilityIdentifier("row.quote.reveal")
  }
}

/// The small card: one status line of a fixed height (`HomeNoteCardContent.status`) and a trailing slot of a fixed width,
/// reserved in every state: in mobile data mode a card left not found or failed shows its load button there (R7: the
/// lookup asked only the open sessions).
struct HomeQuoteSmallCard: View {
  let content: HomeNoteCardContent
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteStatusLineHeight
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      Label(content.status.text, systemImage: content.status.symbol)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      ZStack {
        if content.load != nil {
          Button {
            HomeNoteCardContent.tapLoad(content, actions: actions)
          } label: {
            Image(systemName: "arrow.down.circle").accessibilityLabel("Load post")
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("row.card.load")
        }
      }
      .frame(width: slotWidth)
    }
    .frame(height: height)
  }
}

extension HomeQuoteCard {
  /// The pictures a tap on the quoted author's avatar asks for in mobile data mode (R7): the avatar and the name's
  /// emoji, and the emoji of the text when the card draws it, each once (the text has no button that loads).
  static func waitingForAvatarTap(
    _ post: HomePost, drawsText: Bool, ready: (String, ImageUse) -> Bool
  ) -> [ResolveJob] {
    var jobs = post.profile?.waitingForTap(ready: ready, loadable: HomeTimelineSource.isLoadable) ?? []
    guard drawsText else { return jobs }
    for job in HomeEmojiText.waitingForTap(
      post.text, emoji: post.emoji, ready: ready, loadable: HomeTimelineSource.isLoadable)
    where !jobs.contains(job) {
      jobs.append(job)
    }
    return jobs
  }
}
