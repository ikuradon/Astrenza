import Foundation
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The emoji to react with (docs/spec.md, "Post detail") or to write (docs/spec.md, "The composer"): all of them with an
/// index, and a search among them, which finds people as well: somebody's picture is an emoji. Whatever the keyboard can
/// type can be typed there, too.
struct EmojiPicker: View {
  let emoji: AccountEmoji
  let activity: OwnActivityModel
  /// What is reacted to; nil: the emoji goes into a text.
  let post: EventID?
  /// People are found by the names the user gave them, too.
  let petnames: Petnames
  let pick: (ReactionEmoji) -> Void
  @State private var search = ""
  @State private var board = EmojiBoardModel()
  @State private var people: [SearchPerson] = []
  /// The words whose search has ended.
  @State private var searched = ""
  @State private var suggestions: WritingSuggestions?
  @Environment(\.dismiss) private var dismiss

  /// Found by a search, at most: whoever looks for more types another letter.
  private static let maximumFound = 140

  var body: some View {
    NavigationStack {
      EmojiGrid(model: board, emoji: emoji, activity: activity, post: post, people: people, pick: pick)
        .accessibilityIdentifier("emoji.grid")
        .overlay {
          if board.found?.isEmpty == true, people.isEmpty, searched == words {
            ContentUnavailableView.search(text: search)
          }
        }
        .safeAreaBar(edge: .bottom) {
          if words.isEmpty { EmojiIndex(model: board) }
        }
        .searchable(
          text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type an emoji"
        )
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle(post == nil ? Text("Emoji") : Text("Add a reaction"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if post == nil {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { dismiss() }.accessibilityIdentifier("emoji.close")
            }
          } else {
            // Every tap is a reaction already: there is nothing to cancel.
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { dismiss() }.accessibilityIdentifier("emoji.close")
            }
          }
        }
    }
    .presentationDetents([.medium, .large])
    // What was found last stays until the next is there.
    .task(id: words) {
      guard !words.isEmpty else {
        (people, searched) = ([], "")
        return board.show(found: nil)
      }
      let found = await Self.find(words, among: emoji.lists, board.last, most: Self.maximumFound)
      guard !Task.isCancelled else { return }
      board.show(found: found)
      let named = await people(named: words)
      if !Task.isCancelled { (people, searched) = (named, words) }
    }
  }

  /// On this device. Whoever has no picture is left out: the planet that stands for it has no address to send.
  private func people(named words: String) async -> [SearchPerson] {
    if suggestions == nil { suggestions = emoji.suggestions() }
    return (try? await suggestions?.people(words, petnames: petnames) { $0.emoji != nil }) ?? []
  }

  private var words: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// `found`, away from what is being typed: it goes through some thousand names.
  @concurrent
  static func find(
    _ text: String, among own: EmojiLists, _ last: [ReactionEmoji] = [], most: Int, namesOthers: Bool = true
  ) async -> [ReactionEmoji] {
    found(text, among: own, last, most: most, namesOthers: namesOthers)
  }

  /// What was typed when it is an emoji, then the custom ones with the word in their name, the account's own and those
  /// used last, then the others. People are found by their names, and not by the key their picture is called by.
  nonisolated static func found(
    _ text: String, among own: EmojiLists, _ last: [ReactionEmoji] = [], most: Int, namesOthers: Bool = true
  ) -> [ReactionEmoji] {
    let name = text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
    var seen: Set<ReactionEmoji> = []
    let typed = ReactionEmoji(text).map { [$0] } ?? []
    let used = last.compactMap(\.custom).filter {
      !name.isEmpty && $0.person == nil && $0.shortcode.localizedCaseInsensitiveContains(name)
    }.map(ReactionEmoji.init)
    let others = namesOthers ? UnicodeEmoji.inApp.matching(name, most: most) : []
    let all = typed + own.matching(name, most: most) + used + others
    return Array(all.filter { seen.insert($0).inserted }.prefix(most))
  }
}
