import Compose
import HomeTimeline
import Observation
import TimelineSources

/// What the strip over the keyboard offers for the word being written, read from this device's store.
@MainActor @Observable
final class ComposerSuggestions {
  enum Found: Equatable {
    case people([SearchPerson])
    case hashtags([String])
  }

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
  @ObservationIgnored private var source: WritingSuggestions?

  init(writer: AccountWriter) { self.writer = writer }

  /// What was found last for a word of this kind: it stays while the next letter is looked for.
  func found(for question: Question?) -> Found? {
    switch (question?.kind, last) {
    case (.person?, .people?), (.hashtag?, .hashtags?): last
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
      let people = (try? await source.people(question.query)) ?? []
      new = people.isEmpty ? nil : .people(people)
    case .hashtag:
      let hashtags = (try? await source.hashtags(question.query)) ?? []
      new = hashtags.isEmpty ? nil : .hashtags(hashtags)
    }
    if !Task.isCancelled { last = new }
  }

  private func opened() -> WritingSuggestions? {
    if source == nil, let store = try? writer.backend.timelineStore(for: writer.account) {
      source = WritingSuggestions(store: store, account: writer.account)
    }
    return source
  }
}
