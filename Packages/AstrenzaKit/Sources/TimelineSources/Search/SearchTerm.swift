import ContentParser
import Foundation
import HomeTimeline
import NostrKit

/// What the text in the search field asks for (docs/spec.md, "Search and hashtags").
public enum SearchTerm: Hashable, Sendable {
  case empty
  /// It holds a private key or a piece of one: refused, not looked for anywhere and not kept.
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
    guard !DraftTags.containsPrivateKeyPiece(inWords: text) else {
      self = .privateKey
      return
    }
    guard let words = SearchWords(text) else {
      self = .empty
      return
    }
    switch Self.entity(text) {
    case .npub(let key): self = .person(key)
    case .nprofile(let pointer): self = .person(pointer.pubkey)
    case .note(let id): self = .post(id, NoteHints())
    case .nevent(let pointer): self = .post(pointer.id, NoteHints(explicit: pointer.relays, author: pointer.author))
    case .naddr, nil:
      if Self.couldBeKey(text) {
        // Neither a hashtag, which relays are asked for, nor an address, whose domain is.
        self = .words(words)
      } else if text.contains("@"), let address = NIP05Address(text) {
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

  /// 64 hexadecimal digits in a row may be a private key as well as a public one, and nothing tells which. Asked of the
  /// whole text as typed: `SearchWords` keeps only the start of a long one.
  private static func couldBeKey(_ text: String) -> Bool {
    var digits = 0
    for byte in text.utf8 {
      digits = Character(Unicode.Scalar(byte)).isHexDigit ? digits + 1 : 0
      if digits == 64 { return true }
    }
    return false
  }

  /// What a relay may be asked for when `text` is in the field; `nil` when it stays on this device: it is no words, or
  /// could be a key.
  public static func askable(_ text: String) -> String? {
    guard case .words(let words) = SearchTerm(text), !couldBeKey(text) else { return nil }
    return words.text
  }

  /// `text` is kept nowhere: it holds a private key or a piece of one, or could be one.
  public static func refusesToKeep(_ text: String) -> Bool { SearchTerm(text) == .privateKey || couldBeKey(text) }
}
