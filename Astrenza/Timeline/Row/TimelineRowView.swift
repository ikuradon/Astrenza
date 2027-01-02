import AstrenzaDesign
import HTTPFetch
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Called when a row first appears, so its resolves start (environment, set by `TimelineListView`).
struct TimelineRowActivation: Sendable {
  let handler: @MainActor @Sendable (TimelineRowID) -> Void

  static let none = TimelineRowActivation { _ in }
}

extension EnvironmentValues {
  @Entry var timelineRowActivation = TimelineRowActivation.none
}

/// The shared timeline row. Implements the plan 4.5(a) layout policy: every part reserves its space
/// before it resolves, so only user-started expands and deliberately unclamped growth change height.
/// Every list implementation uses this view unchanged.
struct TimelineRowView: View {
  let row: TimelineRowModel
  @Environment(\.timelineRowActivation) private var activation
  @Environment(\.rowLook) private var look

  var body: some View {
    let state = row.state
    content(state)
      .padding(.horizontal, row.content.bringsMargins ? 0 : 16)
      .padding(.top, row.content.bringsMargins ? 0 : margin)
      .padding(.bottom, bottomPadding)
      .padding(.bottom, CGFloat(state.extraHeight))
      .overlay(alignment: .bottom) {
        // Deliberately unclamped growth (a "missed case"); drawn so it is visible while testing.
        if state.extraHeight > 0 {
          Rectangle().fill(Color.orange.opacity(0.15)).frame(height: CGFloat(state.extraHeight))
        }
      }
      .opacity(state.isDimmedByMute ? 0.35 : 1)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(TimelineRowMarker(rowID: row.id))
      .onAppear { activation.handler(row.id) }
  }

  /// Only posts follow the look, not a gap or the end.
  private var margin: CGFloat { if case .post = row.content { look.margin } else { 12 } }
  /// The action buttons under a post bring room of their own.
  private var bottomPadding: CGFloat {
    if row.content.bringsMargins { return 0 }
    if case .post(let post) = row.content, !post.mute.isOneLine, post.activity == nil {
      return TimelineLayoutPolicy.postBottomPadding
    }
    return margin
  }

  @ViewBuilder
  private func content(_ state: RowResolveState) -> some View {
    switch row.content {
    case .gap:
      GapRowContent()
    case .synthetic(let event):
      HStack(alignment: .top, spacing: 10) {
        AvatarView(resolved: state.isResolved(.authorProfile), seed: event.author.id)
        VStack(alignment: .leading, spacing: 6) {
          NameLine(author: event.author, state: state)
          NoteContent(event: event, state: state)
          ActionBar(counts: state.counts)
        }
      }
    case .post(let post):
      HomePostRowContent(post: post)
    case .homeGap(let gap):
      HomeGapRowContent(id: row.id, gap: gap, end: row.loadEnd)
    case .homeScan(let scan):
      HomeScanRowContent(id: row.id, scan: scan, end: row.loadEnd)
    case .profileHeader(let header):
      ProfileHeaderRowContent(row: header)
    case .end(let end):
      TimelineEndRowContent(id: row.id, end: end, narrowedTo: row.narrowedTo)
        .padding(.bottom, row.hasRoomBelow ? TimelineLayoutPolicy.endRowRoom : 0)
        .overlay(alignment: .bottom) { if end == .exhausted { EndFlag(hasRoomBelow: row.hasRoomBelow) } }
    case .thread(let row):
      PostThreadRowView(row: row)
    }
  }
}

// MARK: - Fixed lines

private struct AvatarView: View {
  let resolved: Bool
  let seed: Int
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize

  var body: some View {
    Circle()
      .fill(resolved ? TimelineAvatarPlaceholder.color(seed: seed) : Color.gray.opacity(0.25))
      .overlay {
        if resolved, let picture = SyntheticPictures.avatar(seed: seed) {
          Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
        }
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
  }
}

/// The synthetic source's resolved pictures, drawn the way the home rows draw what the resolvers bring (the avatar
/// cropped into its circle, media cropped into `MediaBox` cells), so the synthetic scenarios exercise that drawing too.
/// Tall, wide and tiny ones: none may change a box's size.
@MainActor
enum SyntheticPictures {
  static let media = [(10, 3_000), (3_000, 10), (1, 1), (800, 600)].enumerated().compactMap {
    picture(width: $0.element.0, height: $0.element.1, hue: Double($0.offset) / 4)
  }
  private static let avatars = [(40, 2_000), (2_000, 40), (64, 64)].enumerated().compactMap {
    picture(width: $0.element.0, height: $0.element.1, hue: 0.55 + Double($0.offset) / 10)
  }

  static func avatar(seed: Int) -> DecodedImage? {
    avatars.isEmpty ? nil : avatars[abs(seed) % avatars.count]
  }

  private static func picture(width: Int, height: Int, hue: Double) -> DecodedImage? {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    let image = renderer.image { context in
      UIColor(hue: hue, saturation: 0.5, brightness: 0.85, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return image.cgImage.map(DecodedImage.init(cgImage:))
  }

  private static var format: UIGraphicsImageRendererFormat {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return format
  }
}

private struct NameLine: View {
  let author: SyntheticAuthor
  let state: RowResolveState
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.nameLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var nip05Width = TimelineLayoutPolicy.nip05SlotWidth

  var body: some View {
    HStack(spacing: 4) {
      Text(state.isResolved(.authorProfile) ? author.displayName : author.shortNpub)
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
      // NIP-05: fixed slot, empty until verified.
      Image(systemName: "checkmark.seal.fill")
        .font(.caption)
        .foregroundStyle(.tint)
        .opacity(author.hasNIP05 && state.isResolved(.nip05) ? 1 : 0)
        .frame(width: nip05Width)
      Spacer(minLength: 4)
      Text("2m").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
    }
    .frame(height: height)
  }
}

private struct SingleLine: View {
  let text: String
  let systemImage: String
  let baseHeight: CGFloat
  @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1

  var body: some View {
    Label(text, systemImage: systemImage)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: baseHeight * scale)
  }
}

private struct ActionBar: View {
  let counts: ActionCounts
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.actionBarHeight

  var body: some View {
    HStack {
      item("bubble.left", counts.replies)
      item("arrow.2.squarepath", counts.reposts)
      item("heart", counts.reactions)
      item("bolt", counts.zapSats)
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .frame(height: height)
  }

  private func item(_ symbol: String, _ count: Int) -> some View {
    Label {
      Text(count, format: .number).monospacedDigit()
    } icon: {
      Image(systemName: symbol)
    }
    .lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct GapRowContent: View {
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.gapRowHeight

  var body: some View {
    Label("Load more", systemImage: "arrow.down.circle")
      .font(.callout.weight(.medium))
      .foregroundStyle(.tint)
      .frame(maxWidth: .infinity)
      .frame(height: height)
  }
}

// MARK: - Note content

private struct NoteContent: View {
  let event: SyntheticEvent
  let state: RowResolveState
  @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch event.kind {
      case .repost(let target):
        SingleLine(
          text: "reposted a note", systemImage: "arrow.2.squarepath",
          baseHeight: TimelineLayoutPolicy.repostHeaderHeight)
        QuoteCard(
          author: target, resolved: state.isResolved(.repostTarget), muted: false, isLong: true,
          placeholder: "Reposted note")
      case .note:
        if let parent = event.replyTo {
          SingleLine(
            text: "replying to @"
              + (state.isResolved(.replyParentProfile) ? parent.displayName : parent.shortNpub),
            systemImage: "arrowshape.turn.up.left", baseHeight: TimelineLayoutPolicy.replyContextHeight)
        }
        if let warning = event.contentWarning, !state.isContentRevealed {
          ContentWarningCover(reason: warning)
        } else {
          revealedContent
        }
      case .gap:
        EmptyView()
      }
    }
  }

  @ViewBuilder private var revealedContent: some View {
    BodyText(textBody: event.body, state: state)
    if let media = event.media {
      let resolved = state.isResolved(.media)
      MediaBox(media: media, resolved: resolved, pictures: resolved ? SyntheticPictures.media : [])
    }
    if let preview = event.linkPreview {
      LinkPreviewCard(preview: preview, resolved: state.isResolved(.linkPreview))
    }
    if let quote = event.quote {
      QuoteCard(
        author: quote.author, resolved: state.isResolved(.quote), muted: quote.authorIsMuted, isLong: quote.isLong,
        placeholder: quote.source == .quote ? "Quoted note" : "Referenced note")
    }
  }
}

private struct BodyText: View {
  let textBody: TextBody
  let state: RowResolveState
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .footnote) private var showMoreHeight = TimelineLayoutPolicy.showMoreHeight

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      text
        .font(.body)
        .lineLimit(textBody.isLong && !state.isExpanded ? TimelineLayoutPolicy.collapsedLineLimit : nil)
        .fixedSize(horizontal: false, vertical: true)
      if textBody.isLong {
        Text(state.isExpanded ? "Show less" : "Show more")
          .font(.footnote.weight(.medium))
          .foregroundStyle(.tint)
          .frame(height: showMoreHeight)
      }
    }
  }

  private var text: Text {
    textBody.segments.reduce(Text(verbatim: "")) { partial, segment in
      Text("\(partial)\(Text(segment: segment, state: state, dynamicTypeSize: dynamicTypeSize))")
    }
  }
}

extension Text {
  /// One inline segment. Every late-resolving segment keeps the same metrics before and after it resolves.
  @MainActor
  fileprivate init(segment: BodySegment, state: RowResolveState, dynamicTypeSize: DynamicTypeSize) {
    switch segment {
    case .text(let string):
      self = Text(verbatim: string)
    case .customEmoji:
      // Fixed box sized to the line: the same symbol before and after the image "loads". Not `EmojiGlyph` (the home
      // rows' custom emoji): its other metrics would change the layout of every synthetic seed.
      let loaded = state.isResolved(.customEmoji)
      self = Text(Image(systemName: "square.fill"))
        .foregroundStyle(loaded ? Color.orange : Color.gray.opacity(0.3))
    case .mention(let author):
      self = MentionLabelImage.text(for: author, resolved: state.isResolved(.mentionProfiles), size: dynamicTypeSize)
    case .noteLink(let link):
      self = Text(verbatim: link).foregroundStyle(Color.appAccent)
    }
  }
}

private struct ContentWarningCover: View {
  let reason: String
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.contentWarningHeight

  var body: some View {
    RoundedRectangle(cornerRadius: 8)
      .fill(Color.gray.opacity(0.15))
      .frame(height: height)
      .overlay {
        Label("Content warning: \(reason)", systemImage: "eye.slash").font(.footnote).lineLimit(1)
      }
  }
}

private struct LinkPreviewCard: View {
  let preview: LinkPreview
  let resolved: Bool
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.linkPreviewHeight

  var body: some View {
    let loaded = resolved && !preview.fetchFails
    HStack(spacing: 10) {
      Rectangle()
        .fill(loaded ? Color.indigo.opacity(0.35) : Color.gray.opacity(0.2))
        .aspectRatio(1, contentMode: .fit)
      VStack(alignment: .leading, spacing: 2) {
        Text(loaded ? "A synthetic article title that may be long enough to truncate" : preview.url)
          .font(.footnote.weight(.semibold))
          .lineLimit(2)
        Text("example.com").font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .frame(height: height)
    .clipped()
    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
  }
}

private struct QuoteCard: View {
  let author: SyntheticAuthor
  let resolved: Bool
  let muted: Bool
  let isLong: Bool
  let placeholder: String
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.quoteCardHeight

  var body: some View {
    RoundedRectangle(cornerRadius: 8)
      .stroke(Color.gray.opacity(0.3))
      .frame(height: height)
      .overlay(alignment: .topLeading) { content.padding(10) }
      .clipped()
  }

  @ViewBuilder private var content: some View {
    if !resolved {
      Label(placeholder, systemImage: "quote.opening").font(.footnote).foregroundStyle(.secondary)
    } else if muted {
      Label("Muted quote", systemImage: "speaker.slash").font(.footnote).foregroundStyle(.secondary)
    } else {
      // The resolved quote is clamped to the card; "show more" opens it (not in the timeline).
      VStack(alignment: .leading, spacing: 4) {
        Text(author.displayName).font(.footnote.weight(.semibold)).lineLimit(1)
        Text(
          isLong
            ? String(repeating: "A long quoted note that is clamped to the fixed card height. ", count: 6)
            : "A short quoted note."
        )
        .font(.footnote)
        .lineLimit(3)
        if isLong {
          Text("Show more").font(.caption.weight(.medium)).foregroundStyle(.tint)
        }
      }
    }
  }
}
