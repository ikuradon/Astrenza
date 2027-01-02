import AstrenzaDesign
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
}

/// What the people of a row did with the post. A row by post holds both (`HomeActivityGrouping.byPost`).
enum HomeActivityDeed {
  case reposted, liked, reacted, likedAndReposted, reactedAndReposted

  init(_ post: HomePost) {
    let emoji = post.signs.compactMap(\.activity?.emoji)
    let isLike = emoji.allSatisfy { $0 == .heart }
    switch (emoji.isEmpty, post.signs.contains { $0.activity == .repost }) {
    case (true, _): self = .reposted
    case (false, false): self = isLike ? .liked : .reacted
    case (false, true): self = isLike ? .likedAndReposted : .reactedAndReposted
    }
  }
}

extension HomeActivitySentence {
  /// They stand in for the name and the emoji: no text has them.
  private static let nameMark = "\u{E000}"
  private static let emojiMark = "\u{E001}"

  init(_ post: HomePost, _ activity: HomeActivity) {
    let (name, signs) = (Self.nameMark, Self.emojiMark)
    let others = (post.crowd?.count ?? 1) - 1
    let said =
      if case .zap = activity {
        String(localized: "From \(name)", comment: "Mentions: who sent a zap, above its amount")
      } else if others > 0 {
        Self.said(HomeActivityDeed(post), by: name, and: others, with: signs)
      } else {
        Self.said(HomeActivityDeed(post), by: name, with: signs)
      }
    let parts = said.components(separatedBy: name)
    let rest = parts.dropFirst().joined().components(separatedBy: signs)
    beforeName = parts[0]
    afterName = rest[0]
    afterEmoji = rest.dropFirst().joined()
    emoji = rest.count > 1 ? post.signs.compactMap(\.activity?.emoji) : []
  }

  private static func said(_ deed: HomeActivityDeed, by name: String, with signs: String) -> String {
    switch deed {
    case .reposted: String(localized: "\(name) reposted")
    case .liked: String(localized: "\(name) liked")
    case .reacted: String(localized: "\(name) reacted \(signs)", comment: "Mentions: who, and the emoji")
    case .likedAndReposted: String(localized: "\(name) liked and reposted")
    case .reactedAndReposted:
      String(localized: "\(name) reacted \(signs) and reposted", comment: "Mentions: who, and the emoji")
    }
  }

  private static func said(
    _ deed: HomeActivityDeed, by name: String, and others: Int, with signs: String
  ) -> String {
    switch deed {
    case .reposted: String(localized: "\(name) and \(others) others reposted")
    case .liked: String(localized: "\(name) and \(others) others liked")
    case .reacted:
      String(localized: "\(name) and \(others) others reacted \(signs)", comment: "Mentions: who, and the emoji")
    case .likedAndReposted: String(localized: "\(name) and \(others) others liked and reposted")
    case .reactedAndReposted:
      String(
        localized: "\(name) and \(others) others reacted \(signs) and reposted",
        comment: "Mentions: who, and the emoji")
    }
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
      && sentence.emoji.compactMap(\.custom).contains {
        HomeTimelineSource.isLoadable($0.imageURL) && display.image($0.imageURL, $0.use) == nil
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
/// not fit goes in this order: the end of the name, emoji down to one, the words after them. In Japanese the verb is the
/// last of the words, so the sentence says nothing without them.
struct HomeActivitySentenceText: View {
  let post: HomePost
  let sentence: HomeActivitySentence
  /// How much higher than the empty lines the sentence may be: other letters and an emoji's picture make a line a little
  /// higher. Less than a third line.
  @ScaledMetric(relativeTo: .subheadline) private var tolerance = 6.0
  /// The room of four letters and the "…", or of two wide ones: more would cost the verb beside an avatar and the time.
  @ScaledMetric(relativeTo: .subheadline) private var leastName = 50.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let isLarge = dynamicTypeSize.isAccessibilitySize
    Text(verbatim: " ")
      .lineLimit(isLarge ? 2 : 1, reservesSpace: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .leading) {
        if isLarge {
          twoLines.padding(.vertical, -tolerance)
        } else {
          let shown = text(of: name)
          ViewThatFits(in: .horizontal) {
            ForEach(sentence.cuts, id: \.count) { emoji in
              // The name keeps a quarter of the line as long as an emoji can go instead.
              NameThenRest(leastName: leastName, leastShare: emoji.count > 1 ? 0.25 : 0) {
                shown.lineLimit(1)
                rest(with: emoji).lineLimit(1)
              }
            }
          }
        }
      }
      .font(.role(.rowText))
      .multilineTextAlignment(.leading)
  }

  /// The words go on right after the name here too, so it is cut by its letters.
  private var twoLines: some View {
    let name = name
    let names = [name] + [24, 16, 12, 10, 8, 6, 5, 4].compactMap { Self.cut(name, to: $0) }
    let ways =
      names.map { (name: $0, emoji: sentence.emoji[...]) }
      + sentence.cuts.dropFirst().map { (name: names[names.count - 1], emoji: $0) }
    return ViewThatFits(in: .vertical) {
      ForEach(ways.indices, id: \.self) { joined([text(of: ways[$0].name), rest(with: ways[$0].emoji)]) }
      VStack(alignment: .leading, spacing: 0) {
        text(of: name).lineLimit(1)
        rest(with: sentence.emoji.prefix(1), beginsLine: true).lineLimit(1).shrinks(.rowText)
      }
    }
  }

  private var name: [HomeTextRun] {
    guard let profile = post.profile, let shown = profile.name else { return [.text(HomeKeyLabel.short(post.author))] }
    return HomeEmojiText.runs(shown, emoji: profile.emoji)
  }

  /// The first letters of a name and "…", or nil where that is no shorter. An emoji is one letter.
  private static func cut(_ name: [HomeTextRun], to count: Int) -> [HomeTextRun]? {
    let letters = name.flatMap { run -> [HomeTextRun] in
      if case .text(let text) = run { text.map { .text(String($0)) } } else { [run] }
    }
    guard letters.count > count + 1 else { return nil }
    let end = letters.prefix(count).lastIndex { $0 != .text(" ") } ?? 0
    return letters[...end] + [.text("…")]
  }

  private func text(of name: [HomeTextRun]) -> Text {
    let shown = HomeRichText.text(name, style: .subheadline, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
    return joined([Text(verbatim: sentence.beforeName).foregroundStyle(.textSecondary), shown.fontWeight(.semibold)])
  }

  private func rest(with emoji: ArraySlice<ReactionEmoji>, beginsLine: Bool = false) -> Text {
    let afterName = beginsLine ? String(sentence.afterName.trimmingPrefix(" ")) : sentence.afterName
    let words = [afterName, sentence.afterEmoji].map { Text(verbatim: $0).foregroundStyle(.textSecondary) }
    return joined([words[0]] + emoji.map { glyph(of: $0) } + [words[1]])
  }

  /// In its own colours: the grey of the words would fade it.
  private func glyph(of emoji: ReactionEmoji) -> Text {
    if emoji == .heart { return Text(Image(systemName: "heart.fill")).foregroundStyle(.likeSign) }
    guard let custom = emoji.custom else { return Text(verbatim: emoji.content) }
    return EmojiGlyph.text(
      url: custom.imageURL, picture: ResolverDisplay.shared.image(custom.imageURL, custom.use), person: custom.person,
      style: .subheadline, size: dynamicTypeSize)
  }

  private func joined(_ parts: [Text]) -> Text { HomeRichText.joined(parts[...]) }
}

/// The name and what follows it on one line. Where it is too short for both, the end of the name goes, down to its least
/// width, and only then the end of what follows.
private struct NameThenRest: Layout {
  let leastName: CGFloat
  /// Of the line, for the name.
  let leastShare: CGFloat

  /// Asked for its ideal size, as `ViewThatFits` does, it says how long a line has to be to cut nothing but the name.
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    guard subviews.count == 2 else { return .zero }
    let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
    let (name, rest) = (ideal[0].width, ideal[1].width)
    guard let line = proposal.width else {
      let least = min(name, max(leastName, rest * leastShare / (1 - leastShare)))
      return CGSize(width: least + rest, height: max(ideal[0].height, ideal[1].height))
    }
    // An emoji that went with the end of the name no longer counts above the baseline: the line would stand too high.
    let sizes = parts(of: subviews, in: line).map(\.size)
    let below = sizes.map { $0.height - $0[VerticalAlignment.firstTextBaseline] }.max() ?? 0
    return CGSize(width: min(line, name + rest), height: baseline(of: sizes) + below)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    guard subviews.count == 2 else { return }
    let parts = parts(of: subviews, in: bounds.width)
    let baseline = baseline(of: parts.map(\.size))
    var x = bounds.minX
    for (subview, part) in zip(subviews, parts) {
      let y = bounds.minY + baseline - part.size[VerticalAlignment.firstTextBaseline]
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: part.room, height: nil))
      x += part.size.width
    }
  }

  /// The room each of the two gets, and its size there.
  private func parts(of subviews: Subviews, in width: CGFloat) -> [(room: CGFloat, size: ViewDimensions)] {
    // Widths are thirds of points: what adds up to the line must not miss it by the last digit.
    let line = width + 0.01
    let rest = subviews[1].sizeThatFits(.unspecified).width
    let room = max(line - rest, min(max(leastName, line * leastShare), line / 2))
    let name = subviews[0].dimensions(in: ProposedViewSize(width: room, height: nil))
    let left = line - name.width
    return [(room, name), (left, subviews[1].dimensions(in: ProposedViewSize(width: left, height: nil)))]
  }

  private func baseline(of sizes: [ViewDimensions]) -> CGFloat {
    sizes.map { $0[VerticalAlignment.firstTextBaseline] }.max() ?? 0
  }
}
