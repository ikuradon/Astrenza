import AstrenzaDesign
import HomeTimeline
import NostrKit
import Resolvers
import SwiftUI

/// The strip that leads to each section of the emoji (`EmojiBoardModel`) and marks the one at the top edge.
struct EmojiIndex: View {
  let model: EmojiBoardModel
  /// Of its own: those of the list let old ones go.
  @State private var pictures = AccountPictures()
  @State private var position = ScrollPosition()
  @State private var width: CGFloat = 0
  /// A finger moves it, or did a moment ago.
  @State private var isHeld = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let entries = model.index
    let side = side(of: entries.count)
    HStack(spacing: 0) {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(entries) { entry in
            button(for: entry, isCurrent: entry.id == model.current)
              .frame(width: side)
              .accessibilityIdentifier("emoji.index.entry")
          }
        }
      }
      .scrollPosition($position)
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .onScrollPhaseChange { _, phase in isHeld = phase != .idle && phase != .animating }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      if let crossing = model.crossing {
        Divider().padding(.vertical, 10)
        button(for: crossing, isCurrent: false)
          .frame(width: 44)
          .accessibilityIdentifier("emoji.index.crossing")
      }
    }
    .frame(height: 44)
    .font(.title3)
    // As the composer's tools: larger ones would take the room of the emoji.
    .grows(to: .tool)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Kinds of emoji")
    .accessibilityIdentifier("emoji.index")
    .onChange(of: model.current) { showCurrent() }
  }

  /// All of them beside each other where a finger still hits one; else they scroll, and half an entry at the edge says
  /// so.
  private func side(of count: Int) -> CGFloat {
    let share = width / CGFloat(count)
    return share >= 36 ? share : max(40, width / (max(0, (width / 40 - 0.5).rounded(.down)) + 0.5))
  }

  private func showCurrent() {
    guard !isHeld, let place = model.index.firstIndex(where: { $0.id == model.current }) else { return }
    let side = side(of: model.index.count)
    let middle = (CGFloat(place) + 0.5) * side - width / 2
    let end = CGFloat(model.index.count) * side - width
    withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(x: max(0, min(middle, end))) }
  }

  private func button(for entry: EmojiBoardModel.Entry, isCurrent: Bool) -> some View {
    Button {
      model.jump(to: entry.id)
    } label: {
      Group {
        switch entry.sign {
        case .symbol(let name): Image(systemName: name)
        case .emoji(let emoji): EmojiIndexPicture(emoji: emoji, title: entry.title, pictures: pictures)
        }
      }
      .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.textSecondary))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(isCurrent ? AnyShapeStyle.ownMark : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.card))
      .padding(2)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(entry.title)
    .accessibilityAddTraits(isCurrent ? .isSelected : [])
    .accessibilityShowsLargeContentViewer {
      if case .symbol(let name) = entry.sign { Image(systemName: name) }
      Text(verbatim: entry.title)
    }
  }
}

/// The first emoji of an own section, which stands for it; the first letter of its name while pictures wait for a tap.
private struct EmojiIndexPicture: View {
  let emoji: ReactionEmoji
  let title: String
  let pictures: AccountPictures
  @Environment(\.pictureRoute) private var route

  var body: some View {
    let custom = [emoji.custom].compactMap(\.self)
    let isHere = custom.contains {
      pictures.loaded[$0.imageURL] ?? ResolverDisplay.shared.image($0.imageURL, $0.use) != nil
    }
    Group {
      if ResolverDisplay.shared.picturesWait, !isHere {
        Text(verbatim: String(title.prefix(1)))
      } else {
        ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures)
      }
    }
    .task(id: emoji.id) {
      pictures.load(custom, by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
    }
  }
}
