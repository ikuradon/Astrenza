import Compose
import NostrKit
import SwiftUI
import TimelineSources

extension ComposerModel {
  /// Takes the pictures of what was pasted, or let go over the text; `isMore`: something was among it that a post cannot
  /// have, which is said when there is nothing else to say.
  func paste(_ picks: [ComposerPictures.Pick], isMore: Bool) async {
    if !picks.isEmpty { await addPictures(picks) }
    if isMore, picks.isEmpty || problem == nil { refuse(.notPasted) }
  }
}

/// Writing at the cursor (docs/spec.md, "The composer"). Nothing but a tap changes the text here: while a word is being
/// converted from kana, a change by the app would break the keyboard's own.
extension ComposerModel {
  /// There is something in it, or on its way.
  var isWritten: Bool { isPosting || pictures.adding > 0 || thread.posts.contains(where: hasContent) }

  /// The name, the hashtag or the emoji being written; nil also while something is selected.
  var word: WordBeingWritten? {
    guard let cursor = selected, cursor.isEmpty, let word = WordBeingWritten(in: text, at: cursor.upperBound) else {
      return nil
    }
    // Somebody's picture stands there as `:@name:`. Neither that name nor what follows its last colon is one.
    return draft.facePlaces.contains { $0.overlaps(word.range) } ? nil : word
  }

  /// Nil for more than one selection, and for one that is not of this text any more.
  var selected: Range<String.Index>? {
    guard let selection else { return text.endIndex..<text.endIndex }
    guard case .selection(let range) = selection.indices, range.upperBound <= text.endIndex else { return nil }
    return range
  }

  /// Puts the sign a name or a hashtag begins with where the cursor is, before what is selected.
  func begin(_ kind: WordBeingWritten.Kind) {
    ComposerTextEdit.endConversion()
    let place = selected?.lowerBound ?? text.endIndex
    let space = WordBeingWritten.needsSpace(for: kind, after: text[..<place].last) ? " " : ""
    put(space + (kind == .person ? "@" : "#"), in: place..<place)
  }

  func pick(_ person: SearchPerson) {
    ComposerTextEdit.endConversion()
    guard let word, word.kind == .person else { return }
    // What is sent holds the name everybody knows.
    let person = ComposedPerson(key: person.id, name: person.profile.publicName)
    // Whoever is named is meant. Only the first time: a tick taken away by hand stays away.
    if showsQuoted, !tellsQuoted, person.key == people.subject?.pubkey,
      !draft.mentions.contains(where: { $0.key == person.key })
    {
      draft.notTold.remove(person.key)
    }
    finish(word, as: "@" + draft.mention(person, shortKey: HomeKeyLabel.short(person.key)))
  }

  func pick(hashtag: String) {
    ComposerTextEdit.endConversion()
    guard let word, word.kind == .hashtag else { return }
    finish(word, as: "#" + hashtag)
  }

  /// In place of the `:name` being written.
  func pick(_ emoji: ReactionEmoji) {
    ComposerTextEdit.endConversion()
    guard let word, word.kind == .emoji else { return }
    put(written(emoji), in: word.range)
  }

  /// Where the cursor is, in place of what is selected.
  func insert(_ emoji: ReactionEmoji) {
    ComposerTextEdit.endConversion()
    let place = selected ?? text.endIndex..<text.endIndex
    put(written(emoji), in: place)
  }

  /// Those a post is sent with when their names are typed.
  var ownEmoji: [CustomEmoji] { writer.emoji.lists.sections.flatMap(\.emoji).compactMap(\.custom) }

  /// Takes the custom emoji right before the cursor away, name and all; false: there is none.
  func deleteEmoji() -> Bool {
    ComposerTextEdit.endConversion()
    guard let cursor = selected, cursor.isEmpty else { return false }
    if let face = draft.facePlaces.first(where: { $0.upperBound == cursor.lowerBound }) {
      put("", in: face)
      return true
    }
    let before = text[..<cursor.lowerBound]
    let names = (draft.emoji + ownEmoji).map { ":\($0.shortcode):" }
    guard let name = names.first(where: { before.hasSuffix($0) }) else { return false }
    put("", in: text.index(cursor.lowerBound, offsetBy: -name.count)..<cursor.lowerBound)
    return true
  }

  private func written(_ emoji: ReactionEmoji) -> String {
    if let custom = emoji.custom, let person = custom.person {
      let name = writer.emoji.names[person]
      return draft.picture(custom, of: person, named: name, shortKey: HomeKeyLabel.short(person))
    }
    if let custom = emoji.custom { return ":\(draft.shortcode(for: custom)):" }
    // What a like is, as a text has it.
    return emoji == .heart ? "\u{2764}\u{FE0F}" : emoji.content
  }

  /// With a space after it, where the writing goes on.
  private func finish(_ word: WordBeingWritten, as name: String) {
    let hasSpace = text[word.range.upperBound...].first == " "
    let end = hasSpace ? text.index(after: word.range.upperBound) : word.range.upperBound
    put(name + " ", in: word.range.lowerBound..<end)
  }

  func put(_ new: String, in range: Range<String.Index>, staysSelected: Bool = false) {
    var changed = text
    changed.replaceSubrange(range, with: new)
    ComposerTextEdit.replace(range, in: text, with: new, staysSelected: staysSelected)
    guard text != changed else { return }
    // Without the keyboard: the cursor goes to the end.
    text = changed
    selection = nil
  }
}
