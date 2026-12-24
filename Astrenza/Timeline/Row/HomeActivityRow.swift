import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources
import UIKit

/// What somebody did with a post of the account (docs/spec.md, "Mentions"): the sign of it in the avatar's column, who
/// and when on one line, and the account's post as a small card. Every part has one height in every state
/// (`TimelineLayoutPolicy.activityLineHeight`, `activityCardHeight`): a profile, a picture or the post itself that
/// arrives later draws inside it. A zap says how much and its comment above the card, all of it known from the first
/// frame, and has no card when it is for the person. The line opens the person's profile, everything else the post.
struct HomeActivityRow: View {
  let post: HomePost
  let activity: HomeActivity

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      HomeActivitySign(activity: activity)
      VStack(alignment: .leading, spacing: 6) {
        HomeActivityLine(post: post)
        if case .zap(let satoshis, let comment) = activity {
          HomeZapText(
            satoshis: satoshis, comment: comment, spoken: post.card == nil ? Self.spoken(post, activity) : nil)
        }
        if post.card != nil { HomeActivityCard(post: post, spoken: Self.spoken(post, activity)) }
      }
    }
    .background {
      if let card = post.card { HomeOpensNote(id: card.id, hasText: true) }
    }
  }

  /// What VoiceOver says of the row.
  static func spoken(_ post: HomePost, _ activity: HomeActivity) -> String {
    let name = post.profile?.name ?? HomeKeyLabel.short(post.author)
    let did =
      switch activity {
      case .repost: String(localized: "\(name) reposted your post")
      case .reaction(HomeActivity.heart, _): String(localized: "\(name) reacted with a heart to your post")
      case .reaction(let content, _):
        String(localized: "\(name) reacted with \(content.trimmingCharacters(in: [":"])) to your post")
      case .zap(let satoshis, _): spokenZap(ZapText.sats(satoshis), by: name, for: post.card)
      }
    guard let quoted = post.quotedPost, !quoted.isCovered(revealed: false), !quoted.runs.isEmpty else { return did }
    return "\(did): \(quoted.runs.map { HomeRichText.label($0, names: quoted.mentionNames) }.joined())"
  }

  /// The post a zap names may be somebody else's, and until it is stored nobody knows.
  private static func spokenZap(_ sats: String, by name: String, for card: HomeCardNote?) -> String {
    guard let card else { return String(localized: "\(name) zapped you \(sats)") }
    guard let author = card.post?.author, author == card.hints.author else {
      return String(localized: "\(name) zapped you \(sats) for a post")
    }
    return String(localized: "\(name) zapped your post with \(sats)")
  }
}

/// How much somebody zapped, and what they wrote with it.
private struct HomeZapText: View {
  let satoshis: Int64
  let comment: String?
  /// What VoiceOver says of the row when no card does.
  let spoken: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: ZapText.sats(satoshis))
        .fontWeight(.semibold)
        .accessibilityLabel(spoken ?? ZapText.sats(satoshis))
        .accessibilityIdentifier("row.zap.amount")
      if let comment { Text(verbatim: comment).lineLimit(3).accessibilityIdentifier("row.zap.comment") }
    }
    .font(.subheadline)
  }
}

/// The sign of a repost, a zap, a like, or the emoji somebody reacted with. A custom emoji is a picture: grey until it
/// loaded.
private struct HomeActivitySign: View {
  let activity: HomeActivity
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.activityLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var size = TimelineLayoutPolicy.activitySignSize

  var body: some View {
    sign
      .font(.system(size: size))
      .lineLimit(1)
      .frame(width: column, height: height)
      .accessibilityHidden(true)
  }

  @ViewBuilder private var sign: some View {
    switch activity {
    case .repost:
      Image(systemName: "arrow.2.squarepath").foregroundStyle(.green)
    case .zap:
      Image(systemName: "bolt.fill").foregroundStyle(.orange)
    case .reaction(_, let url?):
      if let picture = ResolverDisplay.shared.image(url, .emoji) {
        Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFit().frame(width: size, height: size)
      } else {
        RoundedRectangle(cornerRadius: size * 0.2).fill(Color.gray.opacity(0.25)).frame(width: size, height: size)
      }
    case .reaction(HomeActivity.heart, _):
      Image(systemName: "heart.fill").foregroundStyle(.pink)
    case .reaction(let emoji, _):
      Text(verbatim: emoji)
    }
  }
}

/// Who did it, one button: it opens their profile, or in mobile data mode loads their pictures and the emoji first, as
/// a repost's strip does (`HomeRepostStrip`).
private struct HomeActivityLine: View {
  let post: HomePost
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.activityLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var avatarSize = TimelineLayoutPolicy.activityAvatarSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.picturesWait
      ? post.waitingForAvatarTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      : []
    Button {
      if waiting.isEmpty {
        actions.openAuthor(post.author)
      } else {
        for job in waiting { actions.perform(.load(job)) }
      }
    } label: {
      HStack(spacing: 6) {
        HomeAvatarCircle(
          author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, size: avatarSize,
          waiting: !waiting.isEmpty)
        name
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        Spacer(minLength: 4)
        HomeRowTime(createdAt: post.createdAt)
      }
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(waiting.isEmpty ? "Open profile" : "Load picture")
    .accessibilityValue(HomeRowTime.text(post.createdAt))
    .accessibilityIdentifier(waiting.isEmpty ? "row.activity.author" : "row.activity.author.load")
  }

  private var name: Text {
    guard let profile = post.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.short(post.author))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .subheadline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// The account's post: its text without links of its own, what it has instead of one, or why it does not show
/// (`HomeNoteCardContent`).
private struct HomeActivityCard: View {
  let post: HomePost
  let spoken: String
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.activityCardHeight
  @ScaledMetric(relativeTo: .footnote) private var padding = TimelineLayoutPolicy.quoteCardPadding
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let display = ResolverDisplay.shared
    let content = HomeNoteCardContent.activity(
      post, mobileData: display.mobileData, ownRelaysOnly: display.ownRelaysOnly)
    HStack(spacing: 8) {
      Button {
        if let card = post.card { actions.openNote(card.id) }
      } label: {
        said(content)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: height)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(spoken)
      .accessibilityIdentifier("row.activity.post")
      if content.load != nil {
        Button {
          HomeNoteCardContent.tapLoad(content, actions: actions)
        } label: {
          Image(systemName: "arrow.down.circle").font(.footnote).accessibilityLabel("Load note")
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("row.card.load")
      }
    }
    .padding(.horizontal, padding)
    .padding(.vertical, TimelineLayoutPolicy.activityCardInset)
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
  }

  @ViewBuilder private func said(_ content: HomeNoteCardContent) -> some View {
    if let quoted = post.quotedPost, !quoted.isCovered(revealed: false) {
      if !quoted.runs.isEmpty {
        text(quoted).lineLimit(TimelineLayoutPolicy.activityCardLines)
      } else if case .media(let media) = quoted.body, let first = media.first {
        Label(first.isVideo ? "Video" : "Picture", systemImage: first.isVideo ? "video" : "photo").lineLimit(1)
      } else {
        Label("Quotes another note", systemImage: "quote.opening").lineLimit(1)
      }
    } else {
      Label(content.status.text, systemImage: content.status.symbol).lineLimit(1)
    }
  }

  /// A link in the text would take the taps that open the post.
  private func text(_ quoted: HomePost) -> Text {
    let runs = quoted.runs.map { run in
      if case .emoji = run { run } else { HomeTextRun.text(HomeRichText.label(run, names: quoted.mentionNames)) }
    }
    return HomeRichText.text(runs, style: .footnote, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }
}
