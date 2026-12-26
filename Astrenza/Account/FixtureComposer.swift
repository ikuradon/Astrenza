#if DEBUG
  import NostrCrypto
  import NostrKit

  extension FixtureTimeline {
    /// What the composer of the account that writes suggests: whom it follows, a post of its own with two people and
    /// hashtags, older than what Home reaches, a person who has the name of another one, and one whose name is written
    /// in hiragana before it is converted.
    static let composing: [Event] = {
      let namesake = event(
        author: 140, at: start, kind: 0, tags: [],
        content: #"{"name":"Example Author 3","nip05":"other@example.com"}"#)
      let hanako = event(author: 141, at: start, kind: 0, tags: [], content: #"{"name":"ハナコ"}"#)
      let written = start - 20 * 86_400
      let follows = EventDraft(
        kind: 3, content: "", tags: (2...13).map { ["p", FixtureData.key($0).hex] }, createdAt: written)
      let post = EventDraft(
        kind: 1, content: "An older post of the account's own. #Synthetic #テスト #写真",
        tags: [5, 141].map { ["p", FixtureData.key($0).hex] } + ["synthetic", "テスト", "写真"].map { ["t", $0] },
        createdAt: written)
      return [namesake, hanako] + [follows, post].compactMap { try? FixtureData.writerKey.sign($0) }
    }()
  }
#endif
