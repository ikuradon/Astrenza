import NostrCrypto
import NostrKit
import RelayCore

/// What the user changes in the account's list of custom emoji.
public enum EmojiListChange: Hashable, Sendable {
  /// `relay`: where the set's maker writes.
  case add(EventCoordinate, relay: RelayURL?)
  case leave(EventCoordinate)
  /// A single emoji of the list, by the address of its picture: two of one name are two.
  case remove(picture: String)
  /// The sets in the order they were put into.
  case order([EventCoordinate])

  fileprivate func apply(to tags: inout [Tag]) {
    switch self {
    case .add(let set, let relay):
      guard !tags.contains(where: { EmojiList.set(of: $0) == set }) else { return }
      tags.append(Tag(["a", "\(set)"] + [relay?.string].compactMap(\.self)))
    case .leave(let set): tags.removeAll { EmojiList.set(of: $0) == set }
    case .remove(let picture): tags.removeAll { CustomEmoji(tag: $0)?.imageURL == picture }
    case .order(let order):
      // They change places among themselves: what stands between them stays there.
      let places = tags.indices.filter { EmojiList.set(of: tags[$0]) != nil }
      let sorted = Self.sorted(places.map { tags[$0] }, by: order) { EmojiList.set(of: $0) }
      for (place, tag) in zip(places, sorted) { tags[place] = tag }
    }
  }

  /// `elements` as `order` has their sets. One it does not name, which another app added meanwhile, comes after them.
  public static func sorted<Element>(
    _ elements: [Element], by order: [EventCoordinate], set: (Element) -> EventCoordinate?
  ) -> [Element] {
    let ranks = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
    return elements.enumerated()
      .map { (rank: set($0.element).flatMap { ranks[$0] } ?? order.count, place: $0.offset, element: $0.element) }
      .sorted { ($0.rank, $0.place) < ($1.rank, $1.place) }
      .map(\.element)
  }
}

extension EventDraft {
  /// The account's list of custom emoji (NIP-51, kind 10030) after the changes, in their order: nil when they change
  /// nothing. As with the bookmarks (`bookmarkList`): `list` is the newest one, which another app may have written, and
  /// everything else in it stays as it is, tags of any other kind, those this app cannot read and the content, which is
  /// its private part. A new set comes last.
  public static func emojiList(_ list: Event?, _ changes: [EmojiListChange], createdAt: Int64) -> EventDraft? {
    let before = list?.tags ?? []
    var tags = before
    for change in changes { change.apply(to: &tags) }
    guard tags != before else { return nil }
    return EventDraft(
      kind: EmojiList.kind, content: list?.content ?? "", tags: tags, createdAt: time(createdAt, after: list))
  }
}
