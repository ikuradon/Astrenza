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
  /// Many times more than are on the screen: thousands of an account's own would fill the memory.
  @State private var pictures = AccountPictures(atMost: 400)
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// Found by a search, at most: whoever looks for more types another letter.
  private static let maximumFound = 140

  private struct Shelf: Identifiable {
    let id: String
    let title: String?
    let emoji: [ReactionEmoji]
  }

  var body: some View {
    let shelves = words.isEmpty ? general : found
    NavigationStack {
      List {
        sections(shelves)
        if words.isEmpty {
          if emoji.lists.emojiCount > 0 || emoji.notFound > 0 { summary }
          sections(own)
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

  private var general: [Shelf] {
    [
      Shelf(id: "last", title: String(localized: "Last used"), emoji: last),
      Shelf(id: "common", title: String(localized: "Common"), emoji: EmojiNames.common),
    ].filter { !$0.emoji.isEmpty }
  }

  private var own: [Shelf] {
    emoji.lists.sections.map { section in
      Shelf(id: "own.\(section.id)", title: section.title ?? String(localized: "Your emoji"), emoji: section.emoji)
    }
  }

  private var found: [Shelf] {
    let found = Self.found(words, among: emoji.lists, last, most: Self.maximumFound)
    return found.isEmpty ? [] : [Shelf(id: "found", title: nil, emoji: found)]
  }

  /// What was typed when it is an emoji, then the custom ones with the word in their name, the account's own and those
  /// used last, then the others.
  static func found(
    _ text: String, among own: EmojiLists, _ last: [ReactionEmoji] = [], most: Int, namesOthers: Bool = true
  ) -> [ReactionEmoji] {
    let name = text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
    var seen: Set<ReactionEmoji> = []
    let typed = ReactionEmoji(text).map { [$0] } ?? []
    let used = last.filter { !name.isEmpty && $0.custom?.shortcode.localizedCaseInsensitiveContains(name) == true }
    let all = typed + own.matching(name, most: most) + used + (namesOthers ? others(name, most: most) : [])
    return Array(all.filter { seen.insert($0).inserted }.prefix(most))
  }

  private static func others(_ name: String, most: Int) -> [ReactionEmoji] {
    let isEnglish = name.allSatisfy(\.isASCII)
    return isEnglish ? EmojiNames.matching(name, most: most) : JapaneseEmojiNames.inApp.matching(name, most: most)
  }

  // MARK: Rows

  private func sections(_ shelves: [Shelf]) -> some View {
    ForEach(shelves) { shelf in
      Section {
        ForEach(rows(of: shelf)) { row in
          EmojiRow(
            emoji: row.emoji, columns: columns, activity: activity, post: post, pictures: pictures, pick: pick)
        }
      } header: {
        if let title = shelf.title { Text(verbatim: title) }
      }
      .listRowSeparator(.hidden)
      .listSectionSeparator(.hidden)
    }
  }

  /// How many the account has and since when it lists them, to be compared with another app, and what is missing of them.
  private var summary: some View {
    Section {
      VStack(alignment: .leading, spacing: 2) {
        count.accessibilityIdentifier("emoji.count")
        if emoji.notFound > 0 {
          Text("\(emoji.notFound) sets were not found").accessibilityIdentifier("emoji.notFound")
        }
      }
      .font(.footnote)
      .foregroundStyle(.secondary)
    }
    .listRowSeparator(.hidden)
    .listSectionSeparator(.hidden)
  }

  private var count: Text? {
    let lists = emoji.lists
    guard let time = lists.listedAt else { return nil }
    let day = Date(timeIntervalSince1970: TimeInterval(time)).formatted(date: .numeric, time: .omitted)
    if lists.setCount > 0 { return Text("\(lists.setCount) sets, \(lists.emojiCount) emoji, list of \(day)") }
    return lists.emojiCount > 0 ? Text("\(lists.emojiCount) emoji, list of \(day)") : Text("List of \(day)")
  }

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
            .frame(maxWidth: .infinity, minHeight: 44)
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
    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
    .task(id: emoji.map(\.id)) {
      pictures.load(
        emoji.compactMap { $0.custom?.imageURL }, as: .emoji, by: route,
        mayDownload: !ResolverDisplay.shared.picturesWait)
    }
  }
}
