import NostrKit
import RelayCore
import StoreCore

/// Whose posts a timeline shows that is not a part of Home (docs/spec.md, "Timelines").
public enum TimelineSubject: Hashable, Sendable {
  /// What this person's own Home shows: whom they follow, and themselves.
  case home(of: PublicKey)
  /// Everybody's posts with one of the hashtags, in lower case (NIP-24), on the account's own read relays.
  case hashtags([String])
  /// The people a list names (`PeopleList`). `hints`: relays that may have it besides those its owner writes to.
  case list(EventCoordinate, hints: [RelayURL] = [])
  /// What the user asks relays for.
  case filter(PostFilter)

  public static func hashtag(_ hashtag: String) -> Self { .hashtags([hashtag]) }

  /// Of a longer follow list the last ones are read: new follows are put at its end.
  public static let followLimit = 1000

  /// Every post of it the store holds, given the people it shows (none for one that is anybody's); with `seenOn`, only
  /// what one of those relays sent.
  public func filter(authors: [PublicKey]) -> Filter {
    switch self {
    case .home, .list: Filter(authors: authors, kinds: PostFilter.kinds)
    case .hashtags(let hashtags): Filter(kinds: [1], tagValues: ["t": hashtags])
    case .filter(let filter): filter.posts
    }
  }

  /// The relays the timeline is about: a post none of them sent does not belong to it, wherever else it is; empty: that
  /// makes no difference.
  public var seenOn: Set<RelayURL> { if case .filter(let filter) = self { Set(filter.relays) } else { [] } }

  /// Whose Home or list it is: relays are asked first whom it names.
  public var owner: PublicKey? {
    switch self {
    case .home(let person): person
    case .list(let address, _): address.pubkey
    case .hashtags, .filter: nil
    }
  }

  /// The posts every relay of it is asked for alike, whoever wrote them; nil: each is asked for some of its people.
  public var asked: Filter? { owner == nil ? filter(authors: []) : nil }
}
