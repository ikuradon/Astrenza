import HTTPFetch
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// What a row of Mentions says people did: a whole sentence of the catalog, cut where something else than its words
/// stands, the newest person's name and the emoji.
struct HomeActivitySentence: Equatable {
  let beforeName: String
  let afterName: String
  let afterEmoji: String
  /// What they reacted with, the newest first; none where the words say it all, as for a like.
  let emoji: [ReactionEmoji]

  /// They stand in for the name and the emoji: no text has them.
  private static let nameMark = "\u{E000}"
  private static let emojiMark = "\u{E001}"

  init(_ post: HomePost, _ activity: HomeActivity) {
    let (name, signs) = (Self.nameMark, Self.emojiMark)
    let others = (post.crowd?.count ?? 1) - 1
    let used = post.signs.compactMap(\.activity?.emoji)
    let isLike = used.allSatisfy { $0 == .heart }
    let said =
      switch activity {
      case .zap: String(localized: "From \(name)", comment: "Mentions: who sent a zap, above its amount")
      case .repost where others > 0: String(localized: "\(name) and \(others) others reposted")
      case .repost: String(localized: "\(name) reposted")
      case .reaction where isLike && others > 0: String(localized: "\(name) and \(others) others liked")
      case .reaction where isLike: String(localized: "\(name) liked")
      case .reaction where others > 0:
        String(localized: "\(name) and \(others) others reacted \(signs)", comment: "Mentions: who, and the emoji")
      case .reaction: String(localized: "\(name) reacted \(signs)", comment: "Mentions: who, and the emoji")
      }
    let parts = said.components(separatedBy: name)
    let rest = parts.dropFirst().joined().components(separatedBy: signs)
    beforeName = parts[0]
    afterName = rest[0]
    afterEmoji = rest.dropFirst().joined()
    emoji = rest.count > 1 ? used : []
  }

  /// The emoji there may be room for: all of them, or fewer, at least one.
  var cuts: [ArraySlice<ReactionEmoji>] {
    emoji.isEmpty ? [[]] : (1...emoji.count).reversed().map { emoji.prefix($0) }
  }
}

/// The sentence, which opens the person, or the list of everybody. While an emoji of it waits for a tap in mobile data
/// mode, a tap loads what waits in the whole row.
struct HomeActivitySentenceButton: View {
  let post: HomePost
  let activity: HomeActivity
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let sentence = HomeActivitySentence(post, activity)
    let display = ResolverDisplay.shared
    let isWaiting =
      display.picturesWait
      && sentence.emoji.compactMap(\.custom?.imageURL).contains {
        HomeTimelineSource.isLoadable($0) && display.image($0, .emoji) == nil
      }
    Button {
      if isWaiting { actions.loadPictures(of: post) } else { actions.openPeople(of: post) }
    } label: {
      HomeActivitySentenceText(post: post, sentence: sentence).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The sentence on one line, or at the accessibility text sizes on two, which it has from the first frame on. What does
/// not fit goes in this order: emoji down to one, the words after them, the name.
private struct HomeActivitySentenceText: View {
  let post: HomePost
  let sentence: HomeActivitySentence
  /// How much higher than the empty lines the sentence may be: other letters and an emoji's picture make a line a little
  /// higher. Less than a third line.
  @ScaledMetric(relativeTo: .subheadline) private var tolerance = 6.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let isLarge = dynamicTypeSize.isAccessibilitySize
    Text(verbatim: " ")
      .lineLimit(isLarge ? 2 : 1, reservesSpace: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .leading) {
        ViewThatFits(in: isLarge ? .vertical : .horizontal) {
          ForEach(sentence.cuts, id: \.count) { joined([name, rest(with: $0)]) }
          if isLarge {
            VStack(alignment: .leading, spacing: 0) {
              name.lineLimit(1)
              rest(with: sentence.emoji.prefix(1), beginsLine: true).lineLimit(1).minimumScaleFactor(0.6)
            }
          } else {
            NameThenRest {
              name.lineLimit(1)
              rest(with: sentence.emoji.prefix(1)).lineLimit(1)
            }
          }
        }
        .padding(.vertical, isLarge ? -tolerance : 0)
      }
      .font(.subheadline)
      .multilineTextAlignment(.leading)
  }

  private var name: Text {
    joined([Text(verbatim: sentence.beforeName).foregroundStyle(.secondary), bareName])
  }

  private var bareName: Text {
    guard let profile = post.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.short(post.author)).fontWeight(.semibold)
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .subheadline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
    .fontWeight(.semibold)
  }

  private func rest(with emoji: ArraySlice<ReactionEmoji>, beginsLine: Bool = false) -> Text {
    let afterName = beginsLine ? String(sentence.afterName.trimmingPrefix(" ")) : sentence.afterName
    let words = [afterName, sentence.afterEmoji].map { Text(verbatim: $0).foregroundStyle(.secondary) }
    return joined([words[0]] + emoji.map { glyph(of: $0) } + [words[1]])
  }

  /// In its own colours: the grey of the words would fade it.
  private func glyph(of emoji: ReactionEmoji) -> Text {
    if emoji == .heart { return Text(Image(systemName: "heart.fill")).foregroundStyle(.pink) }
    guard let url = emoji.custom?.imageURL else { return Text(verbatim: emoji.content) }
    return EmojiGlyph.text(
      url: url, picture: ResolverDisplay.shared.image(url, .emoji), style: .subheadline, size: dynamicTypeSize)
  }

  private func joined(_ parts: [Text]) -> Text { HomeRichText.joined(parts[...]) }
}

/// The name and what follows it on one line that is too short for both: the name has half of it, or what the rest leaves.
private struct NameThenRest: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = sizes.map(\.width).reduce(0, +)
    return CGSize(width: min(width, proposal.width ?? width), height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    guard subviews.count == 2 else { return }
    let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
    let name = min(ideal[0], max(bounds.width / 2, bounds.width - ideal[1]))
    let widths = [name, bounds.width - name]
    let sizes = zip(subviews, widths).map { $0.dimensions(in: ProposedViewSize(width: $1, height: nil)) }
    let baseline = sizes.map { $0[VerticalAlignment.firstTextBaseline] }.max() ?? 0
    for index in subviews.indices {
      let y = bounds.minY + baseline - sizes[index][VerticalAlignment.firstTextBaseline]
      subviews[index].place(
        at: CGPoint(x: bounds.minX + (index == 0 ? 0 : sizes[0].width), y: y),
        proposal: ProposedViewSize(width: widths[index], height: nil))
    }
  }
}
