import ContentParser
import HomeTimeline
import NostrKit
import StoreCore

/// Whom and which hashtags the composer suggests while a name or a hashtag is written (docs/spec.md, "The composer").
/// Everything comes from this device: no relay learns what is typed.
public actor WritingSuggestions {
  /// What the account's own posts say.
  private struct Written {
    var follows: Set<PublicKey> = []
    /// Those it wrote to and the hashtags it used, the last ones first; each hashtag as it was written last.
    var people: [PublicKey] = []
    var hashtags: [String] = []
  }

  private let store: any EventStore & Sendable
  private let account: PublicKey
  private let feed: SearchFeed
  private var written: Written?

  /// Own posts read back.
  static let postLimit = 500
  static let limit = 20

  public init(store: any EventStore & Sendable, account: PublicKey) {
    self.store = store
    self.account = account
    feed = SearchFeed(store: store)
  }

  /// Those whose name or address, or the name the user gave them, holds what was typed, the followed ones first; before
  /// anything was typed those the account wrote to last. Only those that are wanted, so that nobody else takes a place.
  public func people(
    _ typed: String, petnames: Petnames = .none, where isWanted: @Sendable (SearchPerson) -> Bool = { _ in true }
  ) async throws -> [SearchPerson] {
    let written = try read()
    guard !typed.isEmpty else {
      let last = try await feed.people(written.people, follows: written.follows, petnames: petnames)
      return Array(last.filter(isWanted).prefix(Self.limit))
    }
    var found: [SearchPerson] = []
    for words in Self.spellings(typed).compactMap(SearchWords.init) {
      let new = try await feed.people(words, follows: written.follows, petnames: petnames, where: isWanted)
      found += new.filter { person in !found.contains { $0.id == person.id } }
    }
    return Array((found.filter(\.isFollowed) + found.filter { !$0.isFollowed }).prefix(Self.limit))
  }

  /// The account's own hashtags that begin with what was typed, then those that hold it. Not the one typed already.
  public func hashtags(_ typed: String) throws -> [String] {
    let used = try read().hashtags
    guard !typed.isEmpty else { return Array(used.prefix(Self.limit)) }
    let words = Self.spellings(typed).compactMap(SearchWords.init)
    let others = used.filter { $0.lowercased() != typed.lowercased() }.map { (tag: $0, folded: [FoldedText($0)]) }
    let begin = others.filter { tag in words.contains { $0.begin(tag.folded) } }.map(\.tag)
    let hold = others.filter { tag in words.contains { $0.areIn(tag.folded) } }.map(\.tag)
    return Array((begin + hold.filter { !begin.contains($0) }).prefix(Self.limit))
  }

  private func read() throws -> Written {
    if let written { return written }
    var new = Written()
    let list = try store.events(matching: Filter(authors: [account], kinds: [3], limit: 1)).first
    new.follows = Set(Self.people(in: list)).subtracting([account])
    var people: Set<PublicKey> = [account]
    var hashtags: Set<String> = []
    for post in try store.events(matching: Filter(authors: [account], kinds: [1], limit: Self.postLimit)) {
      new.people += Self.people(in: post).filter { people.insert($0).inserted }
      guard post.tags.contains(where: { $0.name == "t" }) else { continue }
      for case .hashtag(let hashtag) in NoteContent(event: post).parts.map(\.kind)
      where hashtags.insert(hashtag.tagValue).inserted {
        new.hashtags.append(hashtag.name)
      }
    }
    written = new
    return new
  }

  private static func people(in event: Event?) -> [PublicKey] {
    event?.tags(named: "p").compactMap { $0.value.flatMap(PublicKey.init(hex:)) } ?? []
  }

  /// As typed, and in katakana: a name is written in hiragana before it is converted.
  private static func spellings(_ typed: String) -> [String] {
    var katakana = String.UnicodeScalarView()
    for scalar in typed.unicodeScalars {
      let isHiragana = (0x3041...0x3096).contains(scalar.value)
      katakana.append(isHiragana ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar)
    }
    let other = String(katakana)
    return other == typed ? [typed] : [typed, other]
  }
}
