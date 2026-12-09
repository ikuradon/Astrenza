import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSpikeKit

/// A home post's row (decision 0002, M2b-6b layout policy). What has a fixed size from the first frame: the avatar and
/// the name line (a stored profile later changes their text and colour only), the repost header and card, the
/// content-warning cover, the media boxes (from `imeta dim`, else a fixed aspect; nothing loads yet), and the link and
/// quote placeholders. The text is measured once, at first layout, clamped to `postLineLimit` lines, and never changes.
struct HomePostRowContent: View {
  let post: HomePost

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      HomeAvatar(author: post.author, known: post.profile != nil)
      VStack(alignment: .leading, spacing: 6) {
        HomeNameLine(author: post.author, profile: post.profile, createdAt: post.createdAt)
        HomePostBody(post: post)
      }
    }
  }
}

/// The author's avatar: a placeholder of a fixed size (pictures load with the resolvers, M2b-R).
private struct HomeAvatar: View {
  let author: PublicKey
  let known: Bool
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize

  var body: some View {
    Circle()
      .fill(known ? TimelineAuthorIdentity.publicKey(author).placeholderColor : Color.gray.opacity(0.25))
      .frame(width: size, height: size)
  }
}

/// The fixed-height name line: the stored profile's name, else the short key.
private struct HomeNameLine: View {
  let author: PublicKey
  let profile: HomeProfile?
  let createdAt: Int64
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.nameLineHeight

  var body: some View {
    HStack(spacing: 4) {
      Text(verbatim: profile?.name ?? HomeKeyLabel.short(author))
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
      Spacer(minLength: 4)
      Text(Date(timeIntervalSince1970: TimeInterval(createdAt)), format: .relative(presentation: .numeric))
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .frame(height: height)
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
      Text(verbatim: post.text)
        .font(.body)
        .lineLimit(TimelineLayoutPolicy.postLineLimit)
        .fixedSize(horizontal: false, vertical: true)
    }
    if case .media(let media) = post.body {
      MediaBox(media: Self.box(media), resolved: false)
    }
    if let link = post.link {
      HomeLinkCard(url: link)
    }
    if post.quote != nil {
      HomeNoteCard(title: nil, text: nil, placeholder: "Quoted note")
    }
  }

  /// One box for one item, a fixed grid for several (at most four cells).
  static func box(_ media: [HomeMedia]) -> TimelineSpikeKit.MediaAttachment {
    guard media.count == 1, let item = media.first else { return .gallery(count: min(media.count, 4)) }
    let dim = item.width.flatMap { width in item.height.map { MediaDimension(width: width, height: $0) } }
    return .single(kind: item.isVideo ? .video : .image, dim: dim)
  }
}

/// The fixed-height link card: the URL until previews are fetched.
private struct HomeLinkCard: View {
  let url: String
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.linkPreviewHeight

  var body: some View {
    HStack(spacing: 10) {
      Rectangle().fill(Color.gray.opacity(0.2)).aspectRatio(1, contentMode: .fit)
      Text(verbatim: url).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
      Spacer(minLength: 0)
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
