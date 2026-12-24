import ContentParser
import NostrKit

/// Why a post that looks like spam is one line (docs/spec.md, "Search and hashtags").
public enum SpamReason: Hashable, Sendable {
  case manyHashtags
  case repeatedText
}

/// What looks like spam in a list of anybody's posts: a hashtag's, or what a search finds. The rules look at each post
/// alone; whether a list has a text already is for the list to say (`ListedSpam`).
public struct SpamRules: Sendable {
  // The numbers, all of them here: they are to be tuned.
  /// Different hashtags a post may have, the one its list is about not counted. Measured on public posts: of those with
  /// more than 5 or 8, no more were spam than of all the others.
  static let mostHashtags = 10
  /// Letters a text has at least to count as repeated: many people write the same short one.
  static let fewestLetters = 40
  /// The same for Chinese characters and kana, which say more each.
  static let fewestHanAndKana = 20

  /// The account and those it follows: their posts are never folded.
  private let known: Set<PublicKey>
  private let hashtag: [Unicode.Scalar]?

  /// `hashtag`: the one the list is about.
  public init(known: Set<PublicKey>, hashtag: String? = nil) {
    self.known = known
    self.hashtag = hashtag.map { MuteText($0).scalars }
  }

  /// What the rules see in each post among `events`.
  public func signs(in events: [Event]) -> [EventID: SpamSigns] {
    var signs: [EventID: SpamSigns] = [:]
    for event in events where event.kind == 1 {
      let content = NoteContent(event: event)
      signs[event.id] = SpamSigns(
        isKnown: known.contains(event.pubkey), hasManyHashtags: hasManyHashtags(event, content),
        text: Self.text(content))
    }
    return signs
  }

  /// Its tags and the hashtags in its text, each once.
  private func hasManyHashtags(_ event: Event, _ content: NoteContent) -> Bool {
    let written = content.parts.compactMap { part in
      if case .hashtag(let hashtag) = part.kind { hashtag.name } else { nil }
    }
    let names = Set((event.tags(named: "t").compactMap(\.value) + written).map { MuteText($0).scalars })
    return names.count { !$0.isEmpty && $0 != hashtag } > Self.mostHashtags
  }

  /// The text without links, mentions, hashtags, custom emoji and white space, when enough letters are left.
  private static func text(_ content: NoteContent) -> Int? {
    let written = content.parts.filter { $0.kind == .text }.map { content[$0] }.joined()
    let scalars = MuteText(written).scalars.filter { $0 != " " }
    let letters = scalars.filter(\.properties.isAlphabetic)
    // The long vowel mark is in no script of its own.
    let hanAndKana = letters.count { $0.isHanOrKana || $0 == "ー" }
    // A text in both needs its share of each.
    let share = (letters.count - hanAndKana) * fewestHanAndKana + hanAndKana * fewestLetters
    return share >= fewestLetters * fewestHanAndKana ? scalars.hashValue : nil
  }
}

/// What the rules see in one post, whoever wrote it.
public struct SpamSigns: Hashable, Sendable {
  /// By the account or somebody it follows.
  let isKnown: Bool
  let hasManyHashtags: Bool
  /// Stands for the text, the same for posts that say the same; `nil`: it is too short to tell. A hash, since a list
  /// keeps one for every post it read.
  let text: Int?
}

/// What a list knows about spam among its posts. It lives as long as the list: another one judges again.
struct ListedSpam: Sendable {
  private var signs: [EventID: SpamSigns] = [:]
  /// The post that said each text first.
  private var first: [Int: EventID] = [:]

  /// Newer signs replace older ones: the account may follow somebody else by now.
  mutating func learn(_ signs: [EventID: SpamSigns]) { self.signs.merge(signs) { $1 } }

  /// The post that said the text of `id` first, itself perhaps.
  func first(sayingTheSameAs id: EventID) -> EventID? { signs[id]?.text.flatMap { first[$0] } }

  /// Why the post the list takes or has is one line; `nil`: it is whole. The first post with a text stays whole for as
  /// long as the list holds it (`isFirstHeld`), whatever comes after it.
  mutating func reason(for id: EventID, isFirstHeld: Bool) -> SpamReason? {
    guard let signs = signs[id] else { return nil }
    var isRepeated = false
    if let text = signs.text {
      if isFirstHeld, first[text] != id { isRepeated = true } else { first[text] = id }
    }
    if signs.isKnown { return nil }
    return signs.hasManyHashtags ? .manyHashtags : isRepeated ? .repeatedText : nil
  }
}
