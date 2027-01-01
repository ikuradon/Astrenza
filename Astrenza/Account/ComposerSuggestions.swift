import Compose
import HomeTimeline
import NostrKit
import Observation
import TimelineSources

/// What the strip over the keyboard offers for the word being written, all of it from this device.
@MainActor @Observable
final class ComposerSuggestions {
  enum Found: Equatable {
    case people([SearchPerson])
    case hashtags([String])
    case emoji([ReactionEmoji])
  }

  /// As many as somebody scrolls through instead of typing another letter.
  private static let maximumEmoji = 40

  /// What is looked for: the place of the word does not matter.
  struct Question: Hashable {
    let kind: WordBeingWritten.Kind
    let query: String

    init?(_ word: WordBeingWritten?) {
      guard let word else { return nil }
      (kind, query) = (word.kind, word.query)
    }
  }

  private var last: Found?
  @ObservationIgnored private let writer: AccountWriter
  /// Of the account the composer was opened for, whoever posts.
  @ObservationIgnored private let petnames: PetnamesModel
  @ObservationIgnored private var source: WritingSuggestions?
  /// The account's emoji were asked for. No word that is written goes with that.
  @ObservationIgnored private var hasOpenedEmoji = false

  init(writer: AccountWriter, petnames: PetnamesModel) { (self.writer, self.petnames) = (writer, petnames) }

  /// What was found last for a word of this kind: it stays while the next letter is looked for.
  func found(for question: Question?) -> Found? {
    switch (question?.kind, last) {
    case (.person?, .people?), (.hashtag?, .hashtags?), (.emoji?, .emoji?): last
    default: nil
    }
  }

  func look(for question: Question?) async {
    guard let question, let source = opened() else {
      last = nil
      return
    }
    let new: Found?
    switch question.kind {
    case .person:
      let people = (try? await source.people(question.query, petnames: petnames.names)) ?? []
      new = people.isEmpty ? nil : .people(people)
    case .hashtag:
      let hashtags = (try? await source.hashtags(question.query)) ?? []
      new = hashtags.isEmpty ? nil : .hashtags(hashtags)
    case .emoji:
      let emoji = await emoji(question.query)
      new = emoji.isEmpty ? nil : .emoji(emoji)
    }
    if !Task.isCancelled { last = new }
  }

  /// The account's own by their names, and from the second letter on the others: a smile may be meant with ":D".
  private func emoji(_ name: String) async -> [ReactionEmoji] {
    let book = writer.emoji
    if !hasOpenedEmoji {
      hasOpenedEmoji = true
      await book.readLists()
      Task { await book.open() }
    }
    return await EmojiPicker.find(name, among: book.lists, most: Self.maximumEmoji, namesOthers: name.count > 1)
  }

  private func opened() -> WritingSuggestions? {
    if source == nil, let store = try? writer.backend.timelineStore(for: writer.account) {
      source = WritingSuggestions(store: store, account: writer.account)
    }
    return source
  }
}
