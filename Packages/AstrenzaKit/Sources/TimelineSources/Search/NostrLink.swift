import ContentParser
import Foundation
import HomeTimeline
import NostrKit

/// What a `nostr:` link asks for that another app opens (NIP-21; docs/spec.md, "Links from other apps"). Anybody can
/// write one. Its text is read once, here, and stays nowhere: it may hold a private key.
public enum NostrLink: Hashable, Sendable {
  case person(PublicKey)
  /// Also an article, by its address.
  case post(PostName, NoteHints)
  /// In lower case, as its tag is written (NIP-24).
  case hashtag(String)
  /// Somebody's list of people, for a timeline.
  case people(AddressPointer)
  /// Somebody's set of emoji.
  case emoji(AddressPointer)
  /// It holds a private key or a piece of one: refused, and nothing of it is kept in here.
  case privateKey
  /// It names something the app has no screen for.
  case unknown
  /// It names nothing: cut off, mistyped, or no address at all.
  case unreadable

  /// Longer than any address (NIP-19).
  private static let limit = 5_000

  public init(_ link: String) {
    let scheme = NostrURI.scheme
    guard link.utf8.count <= Self.limit, link.prefix(scheme.count).lowercased() == scheme else {
      self = .unreadable
      return
    }
    let written = String(link.dropFirst(scheme.count))
    let address = written.removingPercentEncoding ?? written
    guard ![written, address].contains(where: DraftTags.containsPrivateKeyPiece(inWords:)) else {
      self = .privateKey
      return
    }
    guard let entity = NostrURI.entity(typed: address) else {
      self = Self.hashtag(address).map(Self.hashtag) ?? .unreadable
      return
    }
    switch SearchTerm(address) {
    case .person(let key): self = .person(key)
    case .post(let post, let hints): self = .post(post, hints)
    default:
      if case .naddr(let pointer) = entity, PeopleList.isList(pointer.coordinate) {
        self = .people(pointer)
      } else if case .naddr(let pointer) = entity, pointer.coordinate.kind == EmojiList.setKind {
        self = .emoji(pointer)
      } else {
        self = .unknown
      }
    }
  }

  /// No standard has an address for a hashtag. "nostr:t:cats" is what other apps write, and "#cats" what people do.
  private static func hashtag(_ address: String) -> String? {
    let isNamed = address.prefix(2).lowercased() == "t:"
    let text = isNamed ? "#" + address.dropFirst(2) : address
    guard text.hasPrefix("#"), case .hashtag(let hashtag) = SearchTerm(text) else { return nil }
    return hashtag
  }
}
