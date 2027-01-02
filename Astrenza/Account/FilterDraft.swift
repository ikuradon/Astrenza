import ContentParser
import Foundation
import NostrKit
import RelayCore
import SyncCore
import TimelineSources

/// The relays and the filter of a timeline while they are edited (docs/spec.md, "Timelines"): as fields, or as the text
/// NIP-01 has for a filter. Either becomes the other, as far as the fields can hold it.
struct FilterDraft: Hashable {
  /// What the fields can ask for.
  struct Fields: Hashable {
    var people: [PublicKey] = []
    /// As typed: several words.
    var hashtags = ""
    /// Only posts that name the account.
    var namesAccount = false
    var hasReposts = true
    /// The words of a search, as typed: what they mean only a relay can say.
    var search = ""
  }

  var relays: [RelayURL] = []
  var fields = Fields()
  /// The filter as text; nil: the fields say what it is.
  private(set) var text: String?
  private let account: PublicKey

  init(account: PublicKey, _ filter: PostFilter? = nil) {
    self.account = account
    guard let filter else { return }
    relays = filter.relays
    if let fields = Fields(filter.posts, account: account) {
      self.fields = fields
    } else {
      text = Self.text(of: filter.posts)
    }
  }

  /// What is asked for; nil while that cannot be, or is anybody's posts on no relay in particular.
  var filter: PostFilter? {
    let posts = text == nil ? fields.posts(account: account) : textPosts
    return posts.flatMap { PostFilter(relays: relays, posts: $0) }
  }

  // MARK: Searching

  /// Words a relay is to search for, kept from the Search tab: the posts it lists there, which are no reposts.
  init(account: PublicKey, searching words: String, on relays: [RelayURL]) {
    self.init(account: account)
    (fields.search, fields.hasReposts) = (words, false)
    self = naming(relays)
  }

  /// Only a relay can find what is asked for.
  var isSearch: Bool { (text == nil ? fields.words : textPosts?.search) != nil }

  /// With these relays when it is a search that names none itself.
  func naming(_ searching: [RelayURL]) -> Self {
    guard isSearch, relays.isEmpty else { return self }
    var draft = self
    draft.relays = Array(searching.compactMap { PostFilter.usable($0) }.prefix(PostFilter.relayLimit))
    return draft
  }

  /// The keyboard writes curly quotes where straight ones are typed, which a relay reads otherwise.
  static func straight(_ text: String) -> String { String(text.map { "“”„".contains($0) ? "\"" : $0 }) }

  // MARK: As text

  var isText: Bool { text != nil }

  /// The text can go back into the fields.
  var hasFields: Bool {
    text == nil || textPosts.flatMap { Fields($0, account: account) } != nil
  }

  /// What the text asks for; an empty one leaves it to the relays.
  private var textPosts: Filter? {
    guard let text, !text.allSatisfy(\.isWhitespace) else { return Filter(kinds: PostFilter.kinds) }
    return try? Self.read(text).filter
  }

  mutating func write(_ text: String) { self.text = text }

  /// The fields become a text, or the text goes into the fields when it fits.
  mutating func showAsText(_ asText: Bool) {
    if asText {
      text = text ?? fields.posts(account: account).map(Self.text(of:)) ?? ""
    } else if let read = textPosts.flatMap({ Fields($0, account: account) }) {
      (fields, text) = (read, nil)
    }
  }

  /// Why the text is no filter; nothing of an empty one, which nobody wrote yet.
  var problem: PostFilter.Problem? {
    guard let text, !text.allSatisfy(\.isWhitespace) else { return nil }
    do throws(PostFilter.Problem) {
      _ = try Self.read(text)
      return nil
    } catch {
      return error
    }
  }

  /// What of the text does not count, in one order.
  var leftOut: [PostFilter.LeftOut] {
    let found = text.flatMap { try? Self.read($0).leftOut } ?? []
    return PostFilter.LeftOut.allCases.filter(found.contains)
  }

  /// As it stands first: curly quotes within a value belong to it. They become straight only in a text that is no JSON
  /// with them, and in the words of a search, as in those of the field.
  private static func read(_ text: String) throws(PostFilter.Problem) -> PostFilter.Reading {
    var reading: PostFilter.Reading
    do throws(PostFilter.Problem) {
      reading = try PostFilter.read(text)
    } catch {
      guard error == .unreadable else { throw error }
      reading = try PostFilter.read(straight(text))
    }
    reading.filter.search = reading.filter.search.map(straight)
    return reading
  }

  private static func text(of posts: Filter) -> String {
    (try? posts.jsonBytes()).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
  }

  /// `text` is not kept: it holds a private key, or is one. The people of a filter are written as 64 digits, as a private
  /// key may be, so digits count only outside a filter and in the words of a search.
  static func refusesToKeep(_ text: String) -> Bool {
    guard let first = text.first(where: { !$0.isWhitespace }), "{[".contains(first) else {
      return SearchTerm.refusesToKeep(text)
    }
    return DraftTags.containsPrivateKeyPiece(inWords: text)
      || (try? read(text).filter.search).map(SearchTerm.refusesToKeep) == true
  }
}

extension FilterDraft.Fields {
  /// `nil`: the filter asks for more than the fields can say.
  init?(_ posts: Filter, account: PublicKey) {
    guard let kinds = posts.kinds, [[1], PostFilter.kinds].contains(kinds) else { return nil }
    guard Set(posts.tagValues.keys).isSubset(of: ["p", "t"]) else { return nil }
    if let named = posts.tagValues["p"], named != [account.hex] { return nil }
    let tags = posts.tagValues["t"] ?? []
    hashtags = tags.map { "#\($0)" }.joined(separator: " ")
    guard tags.isEmpty || HashtagEntry.hashtags(in: hashtags) == tags else { return nil }
    (people, namesAccount) = (posts.authors ?? [], posts.tagValues["p"] != nil)
    (hasReposts, search) = (kinds.contains(6), posts.search ?? "")
  }

  /// `nil`: nothing is searched for.
  var words: String? { search.allSatisfy(\.isWhitespace) ? nil : FilterDraft.straight(search) }

  /// `nil` while something typed is no hashtag.
  func posts(account: PublicKey) -> Filter? {
    var tags: [String: [String]] = namesAccount ? ["p": [account.hex]] : [:]
    if !hashtags.allSatisfy(\.isWhitespace) {
      guard let words = HashtagEntry.hashtags(in: hashtags) else { return nil }
      tags["t"] = words
    }
    return Filter(
      authors: people.isEmpty ? nil : people, kinds: hasReposts ? PostFilter.kinds : [1], tagValues: tags,
      search: words)
  }
}

/// Several hashtags in one field, each with its "#" or without.
enum HashtagEntry {
  /// In lower case, as their tags are written (NIP-24), each once; nil: there is none, or a word is none.
  static func hashtags(in text: String) -> [String]? {
    let words = text.split { $0.isWhitespace || ",、，".contains($0) }
    var hashtags: [String] = []
    for word in words {
      let isMarked = word.hasPrefix("#") || word.hasPrefix("＃")
      guard case .hashtag(let hashtag) = SearchTerm(isMarked ? String(word) : "#\(word)") else { return nil }
      if !hashtags.contains(hashtag) { hashtags.append(hashtag) }
    }
    return hashtags.isEmpty ? nil : hashtags
  }
}
