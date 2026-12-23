import ContentParser
import Foundation
import HomeTimeline
import NostrKit

/// What the text in the search field asks for (docs/spec.md, "Search and hashtags").
public enum SearchTerm: Hashable, Sendable {
  case empty
  /// It holds a private key or begins as one: refused, not looked for anywhere and not kept.
  case privateKey
  case person(PublicKey)
  case post(EventID, NoteHints)
  /// Whom it names, only its domain can say.
  case address(NIP05Address, SearchWords)
  /// In lower case, as its tag is written (NIP-24).
  case hashtag(String)
  case words(SearchWords)

  public init(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let words = SearchWords(text) else {
      self = .empty
      return
    }
    guard !Self.holdsPrivateKey(text) else {
      self = .privateKey
      return
    }
    switch Self.entity(text) {
    case .npub(let key): self = .person(key)
    case .nprofile(let pointer): self = .person(pointer.pubkey)
    case .note(let id): self = .post(id, NoteHints())
    case .nevent(let pointer): self = .post(pointer.id, NoteHints(explicit: pointer.relays, author: pointer.author))
    case .naddr, nil:
      if text.contains("@"), let address = NIP05Address(text) {
        // A bare domain is an address too, but "node.js" is a word.
        self = .address(address, words)
      } else if let hashtag = Self.hashtag(text) {
        self = .hashtag(hashtag)
      } else {
        self = .words(words)
      }
    }
  }

  private static func entity(_ text: String) -> NIP19Entity? {
    let isURI = text.lowercased().hasPrefix(NostrURI.scheme)
    return try? NIP19Entity(bech32: isURI ? String(text.dropFirst(NostrURI.scheme.count)) : text)
  }

  /// The whole text is one hashtag, as the app shows one in a post.
  private static func hashtag(_ text: String) -> String? {
    let parts = NoteContent(text).parts
    guard parts.count == 1, case .hashtag(let hashtag) = parts[0].kind else { return nil }
    return hashtag.tagValue
  }

  /// A whole private key anywhere, or a word that begins as one, also an encrypted one (NIP-49): the rest of it may
  /// have been lost in the copy.
  private static func holdsPrivateKey(_ text: String) -> Bool {
    if DraftTags.containsPrivateKey(text) { return true }
    return text.lowercased().split(whereSeparator: \.isWhitespace).contains { word in
      let word = word.hasPrefix(NostrURI.scheme) ? word.dropFirst(NostrURI.scheme.count) : word
      return word.hasPrefix("nsec1") || word.hasPrefix("ncryptsec1")
    }
  }

  /// The words of a search that may go to a relay; `nil` when they stay on this device: 64 hexadecimal digits in a row
  /// may be a private key as well as a public one, and nothing tells which.
  public static func askable(_ words: SearchWords) -> String? {
    var digits = 0
    for byte in words.text.utf8 {
      digits = Character(Unicode.Scalar(byte)).isHexDigit ? digits + 1 : 0
      if digits == 64 { return nil }
    }
    return words.text
  }
}
