import HTTPFetch
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import UIKit

/// Under the opened post what people did with it (docs/spec.md, "Post detail"): a chip for each emoji with the number of
/// people, the reposts, the quotes and the zaps beside them, and a button for another emoji. A tap on an emoji reacts
/// with it, or takes that reaction back; who it was says a long press
/// (`CollectionTimelineController+ReactionMenu.swift`).
///
/// The emoji come first: what comes in late moves only chips that write nothing.
struct PostReactionsRow: View {
  let reactions: PostThreadReactions
  @Environment(\.accountWriter) private var writer
  @Environment(\.timelineRowActions) private var actions
  /// Counts the taps, as the heart does.
  @State private var taps = 0

  var body: some View {
    ChipLines(spacing: 8) {
      ForEach(reactions.chips) { chip in
        let part = PostReactionsPart.reaction(chip.emoji)
        ReactionChip(part: part, isOwn: chip.isOwn, tint: .accentColor) {
          guard !RowPress.wasLong else { return }
          if writer?.canWrite == true { taps += 1 }
          for post in chip.posts { Task { [writer] in await writer?.toggleReaction(to: post, with: chip.emoji) } }
        } label: {
          ReactionGlyph(emoji: chip.emoji, picturesReady: reactions.picturesReady)
          count(chip.count, isCut: reactions.isCut)
        }
        .accessibilityLabel("\(chip.count) people reacted with \(chip.emoji.spoken)")
        .accessibilityHint(chip.isOwn ? Text("Takes your reaction back") : Text(verbatim: ""))
        .accessibilityAction(named: "Who reacted") { show(part) }
        .accessibilityActions {
          if let set = chip.set {
            Button("Emoji set of this reaction") { actions.perform(.conversation(.showEmojiSet(set))) }
          }
        }
        .accessibilityIdentifier("reaction.chip")
      }
      if reactions.others > 0, let first = reactions.chips.first {
        Button(Self.others(reactions.others)) { show(.reaction(first.emoji)) }
          .font(.subheadline)
          .buttonStyle(.plain)
          .foregroundStyle(.tint)
          .padding(.horizontal, 4)
          .frame(minHeight: 32)
          .accessibilityIdentifier("reaction.others")
      }
      if let counted = reactions.counted, let first = reactions.chips.first {
        Button("\(counted) or more reactions") { show(.reaction(first.emoji)) }
          .font(.subheadline)
          .buttonStyle(.plain)
          .foregroundStyle(.tint)
          .padding(.horizontal, 4)
          .frame(minHeight: 32)
          .accessibilityIdentifier("reaction.counted")
      }
      if reactions.reposts > 0 {
        ReactionChip(part: .reposts, isOwn: reactions.isReposted, tint: .green) {
          show(.reposts)
        } label: {
          Image(systemName: "arrow.2.squarepath").foregroundStyle(.green)
          count(reactions.reposts, isCut: reactions.isCut)
        }
        .accessibilityLabel("Reposted by \(reactions.reposts) people")
        .accessibilityIdentifier("post.reposts")
      }
      if reactions.quotes > 0 {
        ReactionChip(part: nil, isOwn: false, tint: .accentColor) {
          writer?.openList?(.quotes, reactions.post)
        } label: {
          Image(systemName: "quote.bubble").foregroundStyle(.tint)
          count(reactions.quotes, isCut: reactions.quotesAreCut)
        }
        .accessibilityLabel("Quoted in \(reactions.quotes) posts")
        .accessibilityIdentifier("post.quotes")
      }
      if let satoshis = reactions.satoshis {
        ReactionChip(part: .zaps, isOwn: false, tint: .orange) {
          show(.zaps)
        } label: {
          Image(systemName: "bolt.fill").foregroundStyle(.orange)
          Text(verbatim: ZapText.sats(satoshis)).foregroundStyle(.secondary)
        }
        .accessibilityLabel("\(ZapText.sats(satoshis)) in zaps")
        .accessibilityIdentifier("post.zaps")
      }
      ReactionChip(part: nil, isOwn: false, tint: .accentColor) {
        actions.perform(.conversation(.chooseReaction))
      } label: {
        Image(systemName: "face.smiling").imageScale(.large)
        Image(systemName: "plus").imageScale(.small)
      }
      .foregroundStyle(.secondary)
      .accessibilityLabel("Add a reaction")
      .accessibilityIdentifier("reaction.add")
    }
    .tapFeedback(taps)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("post.reactions")
  }

  private static func others(_ count: Int) -> LocalizedStringResource {
    LocalizedStringResource(
      "reactions.others", defaultValue: "\(count) more",
      comment: "Under a post, after its reactions: how many more kinds of emoji there are; opens the list of people")
  }

  private func show(_ part: PostReactionsPart) { actions.perform(.conversation(.showPeople(part))) }

  /// With a "+" when the relays have more than was asked for.
  private func count(_ count: Int, isCut: Bool) -> some View {
    Text(verbatim: count.formatted(.number.notation(.compactName)) + (isCut ? "+" : ""))
      .monospacedDigit()
      .foregroundStyle(.secondary)
  }
}

private struct ReactionChip<Label: View>: View {
  let part: PostReactionsPart?
  let isOwn: Bool
  let tint: Color
  let tap: () -> Void
  @ViewBuilder let label: Label
  @ScaledMetric(relativeTo: .subheadline) private var height = 32.0

  var body: some View {
    Button(action: tap) {
      HStack(spacing: 5) { label }
        .font(.subheadline)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minHeight: height)
        .background(
          isOwn ? AnyShapeStyle(tint.opacity(0.15)) : AnyShapeStyle(Color(.secondarySystemFill)), in: .capsule
        )
        .overlay { if isOwn { Capsule().strokeBorder(tint, lineWidth: 1) } }
        // The row's long press asks which chip is under the finger.
        .background { if let part { ReactionChipAnchor(part: part) } }
        .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isOwn ? .isSelected : [])
  }
}

/// An emoji as a chip and a list draw it: the heart as the heart button, a custom one as its picture in the size of a
/// letter, or its name while pictures wait for a tap. Somebody's picture is their avatar, for which their planet stands
/// in.
struct ReactionGlyph: View {
  let emoji: ReactionEmoji
  /// See `HomeAvatarCircle.picturesReady`.
  let picturesReady: Int
  /// Where the picture comes from when no row's resolvers load it.
  var pictures: AccountPictures?
  /// As a list to choose from draws it.
  var isLarge = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if emoji == .heart {
      Image(systemName: "heart.fill").font(isLarge ? .title : .body).foregroundStyle(.pink)
    } else if let custom = emoji.custom, let person = custom.person {
      HomeAvatarCircle(
        author: person, profile: HomeProfile(name: nil, picture: custom.imageURL), picturesReady: picturesReady,
        size: EmojiGlyph.side(style: isLarge ? .title1 : .body, size: dynamicTypeSize), pictures: pictures)
    } else if let url = emoji.custom?.imageURL {
      let picture = pictures?.loaded[url] ?? ResolverDisplay.shared.image(url, .emoji)
      if picture == nil, ResolverDisplay.shared.picturesWait {
        Text(verbatim: emoji.content).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
      } else {
        EmojiGlyph.text(url: url, picture: picture, style: isLarge ? .title1 : .body, size: dynamicTypeSize)
      }
    } else {
      Text(verbatim: emoji.content).font(isLarge ? .title : .body)
    }
  }
}

extension ReactionEmoji {
  /// What VoiceOver says for it: it names an emoji itself.
  var spoken: String {
    if self == .heart { return String(localized: "heart", comment: "The emoji of a like, read out") }
    if custom?.person != nil {
      return String(localized: "a person’s picture", comment: "What somebody reacted with, in a sentence or alone")
    }
    return custom?.shortcode ?? content
  }
}

/// Lines of chips, as many in each as fit.
private struct ChipLines: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let frames = frames(of: subviews, in: proposal.width ?? .infinity)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    for (subview, frame) in zip(subviews, frames(of: subviews, in: bounds.width)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(of subviews: Subviews, in width: CGFloat) -> [CGRect] {
    var frames: [CGRect] = []
    var (next, line) = (CGPoint.zero, CGFloat.zero)
    for subview in subviews {
      var size = subview.sizeThatFits(.unspecified)
      // One that is wider than a line alone is cut.
      if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
      if next.x > 0, next.x + size.width > width {
        next = CGPoint(x: 0, y: next.y + line + spacing)
        line = 0
      }
      frames.append(CGRect(origin: next, size: size))
      next.x += size.width + spacing
      line = max(line, size.height)
    }
    return frames
  }
}

/// Says where a chip is, for the list's long press; it takes no touch.
struct ReactionChipAnchor: UIViewRepresentable {
  let part: PostReactionsPart

  final class Anchor: UIView {
    var part: PostReactionsPart?
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
  }

  func makeUIView(context: Context) -> Anchor { Anchor() }
  func updateUIView(_ view: Anchor, context: Context) { view.part = part }
}
