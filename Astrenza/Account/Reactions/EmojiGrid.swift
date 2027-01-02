import AstrenzaDesign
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
  /// Found by the same search. They stand below the emoji, and move none of them when they come.
  var people: [SearchPerson] = []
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
                board: model, emoji: emoji, columns: model.board.columns, account: self.emoji, activity: activity,
                post: post, pictures: pictures, pick: pick)
            }
          }
          .frame(height: model.rowHeight)
        }
        if !people.isEmpty {
          EmojiHeading(title: String(localized: "People")).frame(height: model.rowHeight)
          ForEach(people) { person in
            if let picture = person.emoji {
              EmojiPersonRow(person: person, isGiven: post.map(activity.emoji(on:))?.contains(picture) == true) {
                emoji.offered(person)
                pick(picture)
              }
            }
          }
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
      .font(.role(.detailStrong))
      .foregroundStyle(.textSecondary)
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
  /// Asked at a tap alone.
  let board: EmojiBoardModel
  let emoji: [ReactionEmoji]
  let columns: Int
  let account: AccountEmoji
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
          guard board.takesTaps() else { return }
          ButtonKind.quiet.feel()
          pick(emoji)
        } label: {
          ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: true)
            .lineLimit(1)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isGiven ? AnyShapeStyle.ownMark : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.card))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(account.spoken(emoji))
        .accessibilityAddTraits(isGiven ? .isSelected : [])
        .accessibilityIdentifier("emoji.choice")
      }
      ForEach(emoji.count..<max(columns, emoji.count), id: \.self) { _ in
        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
      }
    }
    .task(id: emoji.map(\.id)) {
      let custom = emoji.compactMap(\.custom)
      guard !custom.isEmpty else { return }
      // What the memory holds shows already, and a row that only flies past asks for nothing.
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      pictures.load(custom, by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
    }
  }
}

/// Somebody whose picture can be picked, as a list of people has them.
private struct EmojiPersonRow: View {
  let person: SearchPerson
  let isGiven: Bool
  let pick: () -> Void
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    Button {
      ButtonKind.quiet.feel()
      pick()
    } label: {
      HStack(spacing: 12) {
        SheetAvatar(author: person.id, profile: person.profile, size: size)
        HomePersonLines(person: person.id, profile: person.profile, picturesReady: 0, verdict: nil)
        Spacer(minLength: 0)
      }
      .lineLimit(1)
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(isGiven ? AnyShapeStyle.ownMark : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.card))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isGiven ? .isSelected : [])
    .accessibilityIdentifier("emoji.person")
  }
}

extension SearchPerson {
  /// Their picture to pick.
  var emoji: ReactionEmoji? { profile.emoji(of: id).map(ReactionEmoji.init) }
}
