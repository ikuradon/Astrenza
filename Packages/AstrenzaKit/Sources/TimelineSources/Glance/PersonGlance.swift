import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What this device has of a person, for the card of a long press on their picture (docs/spec.md, "Long press"). Read
/// from the store as it stands: no relay is asked for it.
public struct PersonGlance: Hashable, Sendable {
  /// Their profile, their biography, how many they follow and whether the account is among them, as far as it is stored.
  public let header: ProfileHeader
  /// Their posts on this device, without those they deleted, counted up to `mostPosts`.
  public let posts: Int

  public static let mostPosts = 1_000

  public init(
    of person: PublicKey, for account: PublicKey, in store: any EventStore, petnames: Petnames = .none
  ) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let records = try store.events(matching: Filter(authors: [person], kinds: [0, RelayLists.contactListKind]))
    var header = ProfileHeader(author: person, reader: account)
    _ = header.ingest(records + (try ProfileBio.named(in: records, by: person, store)))
    _ = header.name(petnames)
    self.header = header
    posts = try store.timelineCount(
      matching: Filter(authors: [person], kinds: PostKinds.drawn.sorted()), between: TimelineRange(), newerThan: nil,
      unreadRange: nil, cap: Self.mostPosts)
  }
}
