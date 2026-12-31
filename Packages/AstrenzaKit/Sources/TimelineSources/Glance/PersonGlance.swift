import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What this device has of a person, for the card of a long press on their picture (docs/spec.md, "Long press"). Read
/// from the store as it stands: no relay is asked for it.
public struct PersonGlance: Hashable, Sendable {
  /// Their profile, their biography and how many they follow, as far as they are stored.
  public let header: ProfileHeader
  /// Their stored follow list names the account.
  public let followsAccount: Bool
  /// Their posts on this device, without those they deleted, counted up to `mostPosts`.
  public let posts: Int

  public static let mostPosts = 1_000

  public init(of person: PublicKey, for account: PublicKey, in store: any EventStore) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let records = try store.events(matching: Filter(authors: [person], kinds: [0, RelayLists.contactListKind]))
    var header = ProfileHeader(author: person)
    _ = header.ingest(records)
    self.header = header
    // The newest first, and a store keeps no other.
    let follows = records.first { $0.kind == RelayLists.contactListKind }
    followsAccount = follows.map { RelayLists.follows(contactList: $0).contains(account) } ?? false
    posts = try store.timelineCount(
      matching: Filter(authors: [person], kinds: PostKinds.drawn.sorted()), between: TimelineRange(), newerThan: nil,
      unreadRange: nil, cap: Self.mostPosts)
  }
}
