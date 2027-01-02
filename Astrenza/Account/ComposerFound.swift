import AstrenzaDesign
import NostrKit
import Resolvers
import SwiftUI

/// What else was recognised in the post being written, beside the people in the line over the tools (docs/spec.md, "The
/// composer"): its custom emoji as pictures, and the hashtags as the post is found by them. More than there is room for
/// can be drawn along.
struct ComposerFound: View {
  let emoji: [CustomEmoji]
  let hashtags: [String]

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        if !emoji.isEmpty { ComposerFoundEmoji(emoji: emoji) }
        if !hashtags.isEmpty { names }
      }
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
  }

  private var names: some View {
    HStack(spacing: 6) {
      // Two that look the same can be written with other characters.
      ForEach(Array(hashtags.enumerated()), id: \.offset) { _, hashtag in
        Text(verbatim: "#\(hashtag)")
          .font(.role(.detail))
          .foregroundStyle(.textSecondary)
          .lineLimit(1)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(.control, in: .capsule)
      }
    }
    // Not the whole line: VoiceOver would not get to the emoji.
    .accessibilityElement()
    .accessibilityLabel("Hashtags: \(hashtags.map { "#\($0)" }.formatted(.list(type: .and, width: .narrow)))")
    .accessibilityIdentifier("composer.hashtags")
  }
}

/// One button for all of them, which opens the preview: there they stand in the text.
private struct ComposerFoundEmoji: View {
  let emoji: [CustomEmoji]
  @State private var pictures = AccountPictures()
  @Environment(\.pictureRoute) private var route
  @Environment(\.openComposerPreview) private var openPreview

  var body: some View {
    let found = emoji.map(ReactionEmoji.init)
    Button {
      openPreview.handler()
    } label: {
      HStack(spacing: 4) {
        // Two names can have one picture.
        ForEach(found, id: \.content) { ReactionGlyph(emoji: $0, picturesReady: pictures.ready, pictures: pictures) }
      }
      .frame(minWidth: 44, minHeight: ComposerPeopleLine.height, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Custom emoji: \(found.map(\.spoken).formatted(.list(type: .and, width: .narrow)))")
    .accessibilityHint("Opens the preview")
    .accessibilityIdentifier("composer.customEmoji")
    .task(id: emoji) { pictures.load(emoji, by: route, mayDownload: !ResolverDisplay.shared.picturesWait) }
  }
}
