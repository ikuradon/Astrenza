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
///
/// The avatar and the name line are buttons that open the author's profile; the text has none (decision 0002,
/// "Profiles").
struct HomePostRowContent: View {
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
      case .repost(_, let targetAuthor, _):
        Label("reposted", systemImage: "arrow.2.squarepath")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: headerHeight)
        HomeNoteCard(card: post.card, namedAuthor: targetAuthor, placeholder: "Reposted note")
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
      HomeMediaBox(media: media)
    }
    if let link = post.link {
      HomeLinkCard(url: link, resolved: post.resolved)
    }
    if post.quote != nil {
      HomeNoteCard(card: post.card, namedAuthor: nil, placeholder: "Quoted note")
    }
  }
}

/// The media box of a post: the fixed box (`MediaBox`), its loaded pictures cropped into its cells, and in mobile data
/// mode, while a picture is not loaded, a button over it that loads them (R7). A picture on disk shows without the tap,
/// once its cache read ends: until then the button shows, an overlay, so the box keeps its size.
private struct HomeMediaBox: View {
  let media: [HomeMedia]
  @Environment(\.timelineRowActions) private var actions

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
            for job in waiting { actions.perform(.load(job)) }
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
  @Environment(\.timelineRowActions) private var actions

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
          actions.perform(.load(.preview(url)))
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

/// The fixed-height card of a quoted or reposted note (decision 0002, "Resolvers"): its author and its text clamped to
/// the card, its deletion, its content warning's cover, an unsupported kind, or why it shows none (loading, not found,
/// couldn't load). Every state draws in an overlay of the same frame, clipped to it, so a change of state never changes
/// the row's height. A trailing slot of a fixed width is reserved in every state: in mobile data mode a card left not
/// found or failed shows its load button there (R7: the lookup asked only the open sessions), and the text keeps the
/// same width, and so the same line breaks, in every state.
private struct HomeNoteCard: View {
  let card: HomeCardNote?
  /// The note's author as a reference names it (a repost's `p` tag), shown until the note is stored.
  let namedAuthor: PublicKey?
  let placeholder: String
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
            if let title { Text(verbatim: title).font(.footnote.weight(.semibold)).lineLimit(1) }
            if let text {
              Text(verbatim: text).font(.footnote).lineLimit(4)
            } else {
              Label(status.text, systemImage: status.symbol).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          ZStack(alignment: .top) {
            if ResolverDisplay.shared.mobileData, let card, card.state == .notFound || card.state == .failed {
              Button {
                actions.perform(.load(.note(card.id)))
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

  private var note: HomeRepostedNote? { card?.note }

  private var title: String? {
    guard let note else { return namedAuthor.map(HomeKeyLabel.short) }
    return note.profile?.name ?? HomeKeyLabel.short(note.author)
  }

  /// The note's text, when the card draws it: a kind 1 its author did not delete, without a content warning.
  private var text: String? {
    guard let note, note.isSupported, !note.isDeleted, note.contentWarning == nil else { return nil }
    return note.text
  }

  /// What the card shows instead of the text.
  private var status: (text: String, symbol: String) {
    switch card?.state {
    case .note(let note):
      if note.isDeleted { return ("Deleted note", "trash") }
      if !note.isSupported { return ("Unsupported note (kind \(note.kind))", "doc") }
      let warning = note.contentWarning ?? ""
      return (warning.isEmpty ? "Content warning" : "Content warning: \(warning)", "eye.slash")
    case .notFound: return ("Note not found", "questionmark.circle")
    case .failed: return ("Couldn't load note", "exclamationmark.triangle")
    case .loading, nil: return (placeholder, "quote.opening")
    }
  }
}
