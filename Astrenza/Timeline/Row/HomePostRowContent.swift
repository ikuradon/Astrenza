import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSpikeKit

/// A home post's row (decision 0002, M2b-6b layout policy and "Resolvers"). What has a fixed size from the first frame:
/// the avatar and the name line with its NIP-05 badge slot (a stored profile, a verdict or a loaded picture later
/// changes what they draw, never their size), the repost header and card, the content-warning cover, the media boxes
/// (from `imeta dim`, else a fixed aspect; a loaded picture is cropped into its box), the link card (its title and
/// picture are clamped into it) and the quote card. The text is measured once, at first layout, clamped to
/// `postLineLimit` lines, and never changes: its custom emoji are glyphs of one fixed size, loaded or not.
struct HomePostRowContent: View {
  let post: HomePost

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      HomeAvatar(author: post.author, profile: post.profile)
      VStack(alignment: .leading, spacing: 6) {
        HomeNameLine(
          author: post.author, profile: post.profile, verified: post.resolved.nip05 == .verified,
          createdAt: post.createdAt)
        HomePostBody(post: post)
      }
    }
  }
}

/// The author's avatar: the loaded picture cropped into a fixed circle, else a placeholder of the same size. In mobile
/// data mode, while the avatar or the name's emoji are not loaded, a button inside the circle loads them (R7: the cache
/// alone serves them before a tap); an overlay, so the circle keeps its size.
struct HomeAvatar: View {
  let author: PublicKey
  let profile: HomeProfile?
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = profile?.picture.flatMap { display.image($0, .avatar) }
    let waiting =
      display.mobileData
      ? profile?.waitingForTap(ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable) ?? []
      : []
    Circle()
      .fill(profile != nil ? TimelineAuthorIdentity.publicKey(author).placeholderColor : Color.gray.opacity(0.25))
      .overlay {
        if let picture {
          Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
        }
      }
      .overlay {
        if !waiting.isEmpty {
          Button {
            for job in waiting { display.tap?(job) }
          } label: {
            Image(systemName: "arrow.down.circle").font(.footnote).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Load picture")
        }
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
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
      Text(Date(timeIntervalSince1970: TimeInterval(createdAt)), format: .relative(presentation: .numeric))
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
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

/// A short form of a key for a name line before the profile is stored: `npub1` and the first and last characters.
enum HomeKeyLabel {
  static func short(_ key: PublicKey) -> String {
    guard let npub = try? NIP19Entity.npub(key).bech32() else { return String(key.hex.prefix(12)) }
    return String(npub.prefix(12)) + "…" + String(npub.suffix(4))
  }
}

private struct HomePostBody: View {
  let post: HomePost
  @ScaledMetric(relativeTo: .footnote) private var headerHeight = TimelineLayoutPolicy.repostHeaderHeight
  @ScaledMetric(relativeTo: .body) private var coverHeight = TimelineLayoutPolicy.contentWarningHeight
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch post.body {
      case .repost(_, let targetAuthor, let note):
        Label("reposted", systemImage: "arrow.2.squarepath")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: headerHeight)
        HomeNoteCard(
          title: note.map { $0.profile?.name ?? HomeKeyLabel.short($0.author) }
            ?? targetAuthor.map(HomeKeyLabel.short),
          text: note?.isDeleted == true || note?.contentWarning != nil ? nil : note?.text,
          placeholder: Self.cardPlaceholder(note))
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

  /// What a repost card shows instead of the note's text: the deletion, the content warning's cover, or (before the
  /// note is stored) a placeholder.
  static func cardPlaceholder(_ note: HomeRepostedNote?) -> String {
    if note?.isDeleted == true { return "Deleted note" }
    if let warning = note?.contentWarning { return warning.isEmpty ? "Content warning" : "Content warning: \(warning)" }
    return "Reposted note"
  }

  @ViewBuilder private var content: some View {
    if !post.text.isEmpty {
      let display = ResolverDisplay.shared
      let waiting =
        display.mobileData
        ? HomeEmojiText.waitingForTap(
          post.text, emoji: post.emoji, ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable
        )
        : []
      HomeRichText.text(HomeEmojiText.runs(post.text, emoji: post.emoji), style: .body, size: dynamicTypeSize) {
        display.image($0, .emoji)
      }
      .font(.body)
      .lineLimit(TimelineLayoutPolicy.postLineLimit)
      .fixedSize(horizontal: false, vertical: true)
      .overlay {
        // In mobile data mode a tap on the text loads the emoji its placeholders stand for (R7). A clear button over
        // the measured text: the emoji are glyphs inside one `Text`, which has no per-glyph button, and a visible one
        // beside the text would need room the row does not reserve.
        if !waiting.isEmpty {
          Button {
            for job in waiting { display.tap?(job) }
          } label: {
            Color.clear.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Load emoji")
        }
      }
    }
    if case .media(let media) = post.body {
      HomeMediaBox(media: media)
    }
    if let link = post.link {
      HomeLinkCard(url: link, resolved: post.resolved)
    }
    if post.quote != nil {
      HomeNoteCard(title: nil, text: nil, placeholder: "Quoted note")
    }
  }
}

/// The media box of a post: the fixed box (`MediaBox`), its loaded pictures cropped into its cells, and in mobile data
/// mode, while a picture is not loaded, a button over it that loads them (R7). A picture on disk shows without the tap,
/// once its cache read ends: until then the button shows, an overlay, so the box keeps its size.
private struct HomeMediaBox: View {
  let media: [HomeMedia]

  var body: some View {
    let display = ResolverDisplay.shared
    let cells = Array(media.prefix(4))
    let use = HomeMedia.use(count: media.count)
    let pictures = cells.map { $0.isVideo ? nil : display.image($0.url, use) }
    let waiting = HomeMedia.waitingForTap(
      media, ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
    MediaBox(media: Self.box(media), resolved: false, pictures: pictures)
      .overlay {
        if display.mobileData, !waiting.isEmpty {
          Button {
            for job in waiting { display.tap?(job) }
          } label: {
            Label("Load", systemImage: "arrow.down.circle").font(.footnote).lineLimit(1)
          }
          .buttonStyle(.bordered)
        }
      }
  }

  /// One box for one item, a fixed grid for several (at most four cells).
  static func box(_ media: [HomeMedia]) -> TimelineSpikeKit.MediaAttachment {
    guard media.count == 1, let item = media.first else { return .gallery(count: min(media.count, 4)) }
    let dim = item.width.flatMap { width in item.height.map { MediaDimension(width: width, height: $0) } }
    return .single(kind: item.isVideo ? .video : .image, dim: dim)
  }
}

/// The fixed-height link card: the URL until its page is read; then the page's title (two lines at most) and host,
/// with its picture cropped into the square; a page that names nothing, or cannot be read, keeps the URL. In mobile
/// data mode a page not read yet waits for a tap on the card's button (R7).
private struct HomeLinkCard: View {
  let url: String
  let resolved: HomeResolved
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.linkPreviewHeight

  var body: some View {
    let display = ResolverDisplay.shared
    let preview = resolved.linkPreview
    let picture = preview?.image.flatMap { display.image($0, .preview) }
    HStack(spacing: 10) {
      Rectangle().fill(Color.gray.opacity(0.2)).aspectRatio(1, contentMode: .fit)
        .overlay {
          if let picture { Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill() }
        }
        .clipped()
      VStack(alignment: .leading, spacing: 2) {
        if let title = preview?.title {
          Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(2)
          Text(verbatim: URL(string: url)?.host() ?? url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(verbatim: url).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      Spacer(minLength: 0)
      if display.mobileData, !resolved.linkRead, HomeTimelineSource.isLoadable(url) {
        Button {
          display.tap?(.preview(url))
        } label: {
          Image(systemName: "arrow.down.circle").accessibilityLabel("Load preview")
        }
        .buttonStyle(.borderless)
        .padding(.trailing, 10)
      }
    }
    .frame(height: height)
    .clipped()
    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
  }
}

/// The fixed-height card of a quoted or reposted note: its stored text clamped to the card, or a placeholder.
private struct HomeNoteCard: View {
  let title: String?
  let text: String?
  let placeholder: String
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteCardHeight

  var body: some View {
    RoundedRectangle(cornerRadius: 8)
      .stroke(Color.gray.opacity(0.3))
      .frame(height: height)
      .overlay(alignment: .topLeading) {
        VStack(alignment: .leading, spacing: 4) {
          if let title { Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(1) }
          if let text {
            Text(verbatim: text).font(.footnote).lineLimit(4)
          } else {
            Label(placeholder, systemImage: "quote.opening").font(.footnote).foregroundStyle(.secondary)
          }
        }
        .padding(10)
      }
      .clipped()
  }
}
