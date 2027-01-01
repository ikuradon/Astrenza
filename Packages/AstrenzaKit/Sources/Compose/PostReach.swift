import ContentParser
import NostrCrypto
import NostrKit

/// Whom a post is for besides the people its text names.
public enum PostContext: Hashable, Sendable {
  case alone
  /// The author of the post it answers, and the people that post told.
  case answers(PublicKey, telling: [PublicKey])
  /// The author of the post it quotes.
  case quotes(PublicKey)

  /// People of a conversation a reply tells, with its author and those its text names: a reply to a post that names
  /// hundreds does not call them all again.
  public static let peopleLimit = 50

  /// Only the keys of those the post names are taken over, never the rest of its tags.
  public init(answering post: Event) {
    let named = post.tags(named: "p").compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
    self = .answers(post.pubkey, telling: named)
  }

  /// `written`, the tags a text asks for, with a `p` tag before them for everybody else the post is for: each person
  /// once, and never `account` itself.
  func completed(_ written: [Tag], by account: PublicKey) -> [Tag] {
    var people = written.filter { $0.name == "p" }
    switch self {
    case .alone: break
    case .answers(let author, _): people.insert(["p", author.hex], at: 0)
    case .quotes(let author):
      if !people.contains(where: { $0.value == author.hex }) { people.insert(["p", author.hex], at: 0) }
    }
    var seen: Set = [account.hex]
    people = people.filter { $0.value.map { seen.insert($0).inserted } ?? false }
    if case .answers(_, let others) = self {
      for person in others where people.count < Self.peopleLimit && seen.insert(person.hex).inserted {
        people.append(["p", person.hex])
      }
    }
    return people + written.filter { $0.name != "p" }
  }
}

/// What of a post was recognised (docs/spec.md, "The composer"): read from the very tags it goes out with, so that
/// nothing else can be promised to whoever writes it.
public struct PostReach: Hashable, Sendable {
  /// Everybody the post can tell, in the order of its tags. Never the account that posts it.
  public let people: [PublicKey]
  /// Those of them it does tell.
  public let told: [PublicKey]
  /// As they are looked for: in small letters, without the "#".
  public let hashtags: [String]
  /// The custom emoji that go out with a picture, each once, as the text has them. Any other `:name:` stays letters.
  public let emoji: [CustomEmoji]

  /// `written`: `PostDraft.writtenTags` of the post.
  public init(_ written: [Tag], in context: PostContext, by account: PublicKey, notTold: Set<PublicKey>) {
    let tags = context.completed(written, by: account)
    people = tags.filter { $0.name == "p" }.compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
    told = people.filter { !notTold.contains($0) }
    hashtags = tags.filter { $0.name == "t" }.compactMap(\.value)
    emoji = tags.compactMap(CustomEmoji.init(tag:))
  }

  public var isEmpty: Bool { people.isEmpty && hashtags.isEmpty && emoji.isEmpty }
}

extension PostDraft {
  /// The tags its text asks for when it is posted. None for a text that would be refused for a private key.
  public var writtenTags: [Tag] { writtenTags(people: [], own: []) }

  /// Of those with one name the first counts: `people`, what the pictures of people in the text are by now, then what
  /// was picked, then the account's `own`, which count when they are typed.
  public func writtenTags(people: [CustomEmoji], own: [CustomEmoji]) -> [Tag] {
    let addresses = Dictionary(
      (people + emoji + own).map { ($0.shortcode, $0.imageURL) }, uniquingKeysWith: { first, _ in first })
    let outcome = DraftTags.tags(
      for: written(), emoji: addresses, media: [], references: .init(mentions: true, quotes: true))
    guard case .tags(let tags) = outcome else { return [] }
    return tags
  }
}

extension [Tag] {
  /// Without the `p` tags of these people. A name in the text stays the link it is (NIP-27), and an answer an answer:
  /// that tag alone tells a person, and leads the post to the relays they read.
  func telling(allBut people: Set<PublicKey>) -> [Tag] {
    let keys = Set(people.map(\.hex))
    return filter { tag in tag.name != "p" || tag.value.map { !keys.contains($0) } ?? true }
  }
}
