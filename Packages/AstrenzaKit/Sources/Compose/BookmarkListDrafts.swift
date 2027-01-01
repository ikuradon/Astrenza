import NostrCrypto
import NostrKit
import RelayCore

/// What the list of bookmarks is to hold of one post.
public struct BookmarkChange: Hashable, Sendable {
  public let post: PostName
  /// An article goes in by its address. Another app may have put in the one version it knew, which goes with it.
  public let version: EventID?
  public let isSet: Bool
  /// Where the post was seen.
  public let relay: RelayURL?

  public init(post: PostName, version: EventID? = nil, isSet: Bool, relay: RelayURL? = nil) {
    (self.post, self.version, self.isSet, self.relay) = (post, version, isSet, relay)
  }

  fileprivate func names(_ tag: Tag) -> Bool {
    guard let name = BookmarkList.entry(of: tag)?.name else { return false }
    return name == post || version.map { name == .id($0) } ?? false
  }
}

extension EventDraft {
  /// The account's list of bookmarks (NIP-51, kind 10003) after the changes, in their order: nil when they change
  /// nothing. As with the pinned posts (`pinList`): `list` is the newest one, which another app may have written, and
  /// everything else in it stays as it is, the other bookmarks in their order, tags of any other kind and the content,
  /// which is its private part. A new one comes last, which makes it the newest (`BookmarkList`).
  public static func bookmarkList(
    _ list: Event?, _ changes: [BookmarkChange], createdAt: Int64
  ) -> EventDraft? {
    let before = list?.tags ?? []
    var tags = before
    for change in changes {
      if !change.isSet {
        tags.removeAll(where: change.names)
      } else if !tags.contains(where: change.names) {
        let name = if case .address = change.post { "a" } else { "e" }
        tags.append(Tag([name, change.post.tagValue] + [change.relay?.string].compactMap(\.self)))
      }
    }
    guard tags != before else { return nil }
    return EventDraft(
      kind: BookmarkList.kind, content: list?.content ?? "", tags: tags, createdAt: time(createdAt, after: list))
  }
}
