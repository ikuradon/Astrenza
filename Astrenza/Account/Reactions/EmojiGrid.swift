import HomeTimeline
import NostrKit
import Resolvers
import SwiftUI
import TimelineSources

/// The rows of `EmojiBoardModel`: all emoji to choose from, or what a search found.
///
/// Every row is one view of one height. So a jump goes to a place that is known, and not through thousands of rows whose
/// heights would be measured and whose pictures would be loaded on the way.
struct EmojiGrid: View {
  @Bindable var model: EmojiBoardModel
  let emoji: AccountEmoji
  let activity: OwnActivityModel
  /// What is reacted to: what it was given is marked.
  var post: EventID?
  let pick: (ReactionEmoji) -> Void
  /// Many times more than are on the screen: thousands of an account's own would fill the memory.
  @State private var pictures = AccountPictures(atMost: 400)
  @State private var width: CGFloat = 0
  @AccessibilityFocusState private var heading: EmojiBoard.Section.ID?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(model.board.rows) { row in
          ZStack {
            switch row.content {
            case .title(let title):
              EmojiHeading(title: title).accessibilityFocused($heading, equals: row.id.section)
            case .emoji(let emoji):
              EmojiRow(
                emoji: emoji, columns: model.board.columns, activity: activity, post: post, pictures: pictures,
                pick: pick)
            }
          }
          .frame(height: model.rowHeight)
        }
      }
      .padding(.horizontal, 12)
    }
    .scrollPosition($model.position)
    .onScrollGeometryChange(for: CGFloat.self) {
      $0.contentOffset.y + $0.contentInsets.top
    } action: { _, offset in
      model.scrolled(to: offset)
    }
    .onScrollPhaseChange { _, phase in model.moves(phase != .idle) }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: { new in
      width = new
      model.fit(into: new, dynamicTypeSize)
    }
    .onChange(of: dynamicTypeSize) { _, size in model.fit(into: width, size) }
    .onChange(of: emoji.lists) { _, lists in model.show(lists) }
    .task { await model.readUnicode() }
    // Another account may post now.
    .onChange(of: ObjectIdentifier(emoji), initial: true) { model.open(emoji, activity) }
    .task(id: ObjectIdentifier(emoji)) { await emoji.open() }
    .task(id: model.jumps) {
      guard model.jumps > 0 else { return }
      // The heading it goes to is not there before the list is.
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      heading = model.heading
    }
  }
}

private struct EmojiHeading: View {
  let title: String

  var body: some View {
    Text(verbatim: title)
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.leading, 8)
      .padding(.bottom, 4)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
      .accessibilityAddTraits(.isHeader)
  }
}

/// Emoji beside each other. A view of its own, so that a picture that comes draws those again that are on the screen, and
/// not a list of thousands.
private struct EmojiRow: View {
  let emoji: [ReactionEmoji]
  let columns: Int
  let activity: OwnActivityModel
  let post: EventID?
  let pictures: AccountPictures
  let pick: (ReactionEmoji) -> Void
  @Environment(\.pictureRoute) private var route

  var body: some View {
    let given = post.map(activity.emoji(on:)) ?? []
    HStack(spacing: 0) {
      ForEach(emoji) { emoji in
        let isGiven = given.contains(emoji)
        Button {
          pick(emoji)
        } label: {
          ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: true)
            .lineLimit(1)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isGiven ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(emoji.spoken)
        .accessibilityAddTraits(isGiven ? .isSelected : [])
        .accessibilityIdentifier("emoji.choice")
      }
      ForEach(emoji.count..<max(columns, emoji.count), id: \.self) { _ in
        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
      }
    }
    .task(id: emoji.map(\.id)) {
      let urls = emoji.compactMap { $0.custom?.imageURL }
      guard !urls.isEmpty else { return }
      // What the memory holds shows already, and a row that only flies past asks for nothing.
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      pictures.load(urls, as: .emoji, by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
    }
  }
}
