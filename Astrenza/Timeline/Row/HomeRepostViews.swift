import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import ResolverCore
import SwiftUI
import TimelineSources

/// A repost's strip (decision 0002, "Reposts"), one line of a fixed height from the first frame: the repost icon in the
/// avatar's column, the reposter's small avatar and name (its custom emoji as fixed glyphs), "reposted", and the time of
/// the repost at the end (the reposted note's own time is on its name line), before which the name truncates. A stored
/// profile, a loaded picture or the time passing changes what it draws, never its size. The whole strip is one button
/// that opens the reposter's profile, with the repost's time as its accessibility value (its label names the action);
/// in mobile data mode, while the reposter's avatar or name emoji wait (R7: the cache alone serves them before a tap),
/// the small avatar shows a load icon and a tap loads them instead (the button the reposter's pictures have: the avatar
/// below is the reposted note's author's).
struct HomeRepostStrip: View {
  let post: HomePost
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.repostStripHeight
  @ScaledMetric(relativeTo: .footnote) private var avatarSize = TimelineLayoutPolicy.repostAvatarSize
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize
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
      HStack(spacing: 10) {
        Image(systemName: "arrow.2.squarepath")
          .font(.role(.detail))
          .foregroundStyle(.textSecondary)
          .frame(width: column, alignment: .trailing)
        HStack(spacing: 4) {
          HomeAvatarCircle(
            author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady, size: avatarSize,
            waiting: !waiting.isEmpty
          )
          words.foregroundStyle(.textSecondary).font(.role(.detailStrong)).lineLimit(1)
        }
        // All of it is about them, as the tap is, and not about the post below.
        .pressed(.person(PressedPerson(key: post.author, profile: post.profile, second: post.createdAt)))
        Spacer(minLength: 4)
        HomeRowTime(createdAt: post.createdAt, isBesideName: true)
      }
      .frame(height: height)
      // `Tap.least` high, with the room above it and below.
      .contentShape(Rectangle().inset(by: -Space.tight))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(waiting.isEmpty ? "Open the reposter's profile" : "Load picture")
    .accessibilityValue(HomeRowTime.text(post.createdAt))
    .accessibilityIdentifier(waiting.isEmpty ? "row.repost.strip" : "row.repost.strip.load")
  }

  /// With large letters the name has the room, and the sign alone says what they did.
  @ViewBuilder private var words: some View {
    let name = name.foregroundStyle(Color.primary)
    let sentence = Text("\(name) reposted")
    if dynamicTypeSize.isAccessibilitySize {
      ViewThatFits(in: .horizontal) {
        sentence
        name
      }
    } else {
      sentence
    }
  }

  private var name: Text {
    guard let profile = post.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.fitting(post.author, dynamicTypeSize))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .footnote, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// What a repost draws below its strip until the note it reposts is stored, and in every state that draws no note
/// (decision 0002, "Reposts"): the note's block at a fixed height, a grey avatar, a name line and one status line
/// (loading, not found, couldn't load, deleted, an unsupported kind) beside the slot of mobile data mode's load button,
/// reserved in every state. The name line shows the stored note's author, or before the note is stored the short key of
/// the author the repost names (an untrusted tag never names a profile), else "Reposted post". Every state has the same
/// height, so only the note's arrival changes the row's height, declared.
struct HomeRepostPlaceholder: View {
  let content: HomeNoteCardContent
  @ScaledMetric(relativeTo: .body) private var avatarSize = TimelineLayoutPolicy.avatarSize
  @ScaledMetric(relativeTo: .subheadline) private var nameHeight = TimelineLayoutPolicy.nameLineHeight
  @ScaledMetric(relativeTo: .footnote) private var statusHeight = TimelineLayoutPolicy.repostStatusLineHeight
  @ScaledMetric(relativeTo: .footnote) private var slotWidth = TimelineLayoutPolicy.noteCardButtonSlotWidth
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Rectangle()
        .fill(.standIn)
        .frame(width: avatarSize, height: avatarSize)
        .clipShape(.avatar)
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: content.title ?? String(localized: "Reposted post"))
          .font(.role(.rowName))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: nameHeight)
        HStack(alignment: .top, spacing: 0) {
          Label(content.status.text, systemImage: content.status.symbol)
            .font(.role(.detail))
            .foregroundStyle(.textSecondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          ZStack(alignment: .top) {
            if content.load != nil {
              LoadSign(Text("Load post")) { HomeNoteCardContent.tapLoad(content, actions: actions) }
                .accessibilityIdentifier("row.card.load")
            }
          }
          .frame(width: slotWidth)
        }
        .frame(height: statusHeight)
        .clipped()
      }
    }
  }
}
