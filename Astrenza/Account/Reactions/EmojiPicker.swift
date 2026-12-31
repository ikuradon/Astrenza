import Foundation
import HomeTimeline
import NostrKit
import Resolvers
import SwiftUI
import TimelineSources

extension JapaneseEmojiNames {
  /// Read at the first search in Japanese. The file is made of `common/annotations/ja.xml` of CLDR 49: the names of every
  /// emoji of one sign.
  static let inApp: JapaneseEmojiNames = {
    let file = Bundle.main.url(forResource: "emoji-names-ja", withExtension: "txt")
    return JapaneseEmojiNames(file: file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
  }()
}

/// The emoji to react with (docs/spec.md, "Post detail") or to write (docs/spec.md, "The composer"): those used last,
/// common ones and the account's own, and a search among these and all others. Whatever the keyboard can type can be
/// typed there, too.
struct EmojiPicker: View {
  let emoji: AccountEmoji
  let activity: OwnActivityModel
  /// What is reacted to; nil: the emoji goes into a text.
  let post: EventID?
  let pick: (ReactionEmoji) -> Void
  @State private var search = ""
  @State private var last: [ReactionEmoji] = []
  @State private var pictures = AccountPictures()
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pictureRoute) private var route
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// Found by a search, at most: whoever looks for more types another letter.
  private static let maximumFound = 140

  private struct Shelf: Identifiable {
    let id: String
    let title: String?
    let emoji: [ReactionEmoji]
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(shelves) { shelf in
          Section {
            ForEach(rows(of: shelf)) { row($0.emoji) }
          } header: {
            if let title = shelf.title { Text(verbatim: title) }
          }
          .listRowSeparator(.hidden)
          .listSectionSeparator(.hidden)
        }
      }
      .listStyle(.plain)
      .overlay {
        if shelves.isEmpty { ContentUnavailableView.search(text: search) }
      }
      .searchable(
        text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type an emoji"
      )
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      .navigationTitle(post == nil ? Text("Emoji") : Text("Add a reaction"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.accessibilityIdentifier("emoji.close")
        }
      }
    }
    .presentationDetents([.medium, .large])
    .task {
      // Once: what is tapped here must not move the others.
      last = activity.lastEmoji(columns * 2)
      await emoji.open()
    }
  }

  // MARK: What shows

  private var words: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var shelves: [Shelf] {
    if words.isEmpty {
      let own = emoji.lists.sections.map { section in
        Shelf(id: "own.\(section.id)", title: section.title ?? String(localized: "Your emoji"), emoji: section.emoji)
      }
      return [
        Shelf(id: "last", title: String(localized: "Last used"), emoji: last),
        Shelf(id: "common", title: String(localized: "Common"), emoji: EmojiNames.common),
      ].filter { !$0.emoji.isEmpty } + own
    }
    let found = Self.found(words, among: emoji.lists.sections.flatMap(\.emoji) + last, most: Self.maximumFound)
    return found.isEmpty ? [] : [Shelf(id: "found", title: nil, emoji: found)]
  }

  /// What was typed when it is an emoji, then the custom ones with the word in their name, then the others.
  static func found(
    _ text: String, among custom: [ReactionEmoji], most: Int, namesOthers: Bool = true
  ) -> [ReactionEmoji] {
    let name = text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
    var seen: Set<ReactionEmoji> = []
    let typed = ReactionEmoji(text).map { [$0] } ?? []
    let named = custom.filter { !name.isEmpty && $0.custom?.shortcode.localizedCaseInsensitiveContains(name) == true }
    let all = typed + named + (namesOthers ? others(name, most: most) : [])
    return Array(all.filter { seen.insert($0).inserted }.prefix(most))
  }

  private static func others(_ name: String, most: Int) -> [ReactionEmoji] {
    let isEnglish = name.allSatisfy(\.isASCII)
    return isEnglish ? EmojiNames.matching(name, most: most) : JapaneseEmojiNames.inApp.matching(name, most: most)
  }

  // MARK: Rows

  private struct Row: Identifiable {
    let id: String
    let emoji: [ReactionEmoji]
  }

  private var columns: Int { dynamicTypeSize.isAccessibilitySize ? 4 : 7 }

  private func rows(of shelf: Shelf) -> [Row] {
    stride(from: 0, to: shelf.emoji.count, by: columns).map { start in
      Row(id: "\(shelf.id).\(start)", emoji: Array(shelf.emoji[start..<min(start + columns, shelf.emoji.count)]))
    }
  }

  private func row(_ row: [ReactionEmoji]) -> some View {
    let given = post.map(activity.emoji(on:)) ?? []
    return HStack(spacing: 0) {
      ForEach(row) { emoji in
        let isGiven = given.contains(emoji)
        Button {
          pick(emoji)
        } label: {
          ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: true)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isGiven ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(emoji.spoken)
        .accessibilityAddTraits(isGiven ? .isSelected : [])
        .accessibilityIdentifier("emoji.choice")
      }
      ForEach(row.count..<max(columns, row.count), id: \.self) { _ in
        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
      }
    }
    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
    .task(id: row.map(\.id)) {
      pictures.load(
        row.compactMap { $0.custom?.imageURL }, as: .emoji, by: route,
        mayDownload: !ResolverDisplay.shared.picturesWait)
    }
  }
}
