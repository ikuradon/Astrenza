import NostrCrypto
import NostrKit
import RelayCore

extension EventDraft {
  /// The account's list of pinned posts (NIP-51, kind 10001) with one post more or less: nil when that changes nothing.
  /// As with the follow list (`followList`): `list` is the newest one, which another app may have written, and everything
  /// else in it stays as it is, the other pins in their order, tags of any other kind and the content. A new pin comes
  /// last, which makes it the newest (`PinList`). `relay`: where the post was seen.
  public static func pinList(
    _ list: Event?, pinning post: EventID, _ isPinned: Bool, seenOn relay: RelayURL? = nil, createdAt: Int64
  ) -> EventDraft? {
    func names(_ tag: Tag) -> Bool { tag.name == "e" && tag.value.flatMap(EventID.init(hex:)) == post }
    let tags = list?.tags ?? []
    guard tags.contains(where: names) != isPinned else { return nil }
    let pin = Tag(["e", post.hex] + [relay?.string].compactMap(\.self))
    return EventDraft(
      kind: PinList.kind, content: list?.content ?? "", tags: isPinned ? tags + [pin] : tags.filter { !names($0) },
      createdAt: time(createdAt, after: list))
  }
}
