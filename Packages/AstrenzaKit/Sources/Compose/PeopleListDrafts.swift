import NostrCrypto
import NostrKit

extension EventDraft {
  /// A list of people (NIP-51) with one person more or less: nil when that changes nothing. `list`: the newest one, which
  /// the new one replaces as a whole, so everything else in it stays as it is: the order, tags of any other kind, and the
  /// content, where its private part is. It is always later than `list`, as a follow list is (`followList`).
  public static func peopleList(
    _ list: Event, with person: PublicKey, _ isIn: Bool, createdAt: Int64
  ) -> EventDraft? {
    guard list.tags.contains(where: person.isNamed) != isIn else { return nil }
    return EventDraft(
      kind: list.kind, content: list.content,
      tags: isIn ? list.tags + [["p", person.hex]] : list.tags.filter { !person.isNamed(by: $0) },
      createdAt: time(createdAt, after: list))
  }

  /// A list with somebody on it again who was taken off: as they stood there, whatever else another app changed since.
  /// Nil when they are on it already.
  public static func peopleList(_ list: Event, puttingBack taken: TakenOffList, createdAt: Int64) -> EventDraft? {
    guard !list.tags.contains(where: taken.person.isNamed) else { return nil }
    var tags = list.tags
    for entry in taken.entries {
      let before = entry.before.last { tags.contains($0) }.flatMap(tags.lastIndex(of:))
      // First where it was the first; last where nothing of what stood before it is left.
      tags.insert(entry.tag, at: before.map { $0 + 1 } ?? (entry.before.isEmpty ? 0 : tags.count))
    }
    return EventDraft(kind: list.kind, content: list.content, tags: tags, createdAt: time(createdAt, after: list))
  }

  /// The list under another name; nil when it has that name.
  public static func peopleList(_ list: Event, titled title: String, createdAt: Int64) -> EventDraft? {
    guard PeopleList(event: list)?.title != title else { return nil }
    // Some apps read `name` alone, and those that read both would go on with the old one.
    var tags = list.tags.map { $0.name == "title" ? ["title", title] : $0.name == "name" ? ["name", title] : $0 }
    if !tags.contains(where: { $0.name == "title" }) { tags.append(["title", title]) }
    return EventDraft(kind: list.kind, content: list.content, tags: tags, createdAt: time(createdAt, after: list))
  }

  /// A new follow set. `identifier`: what its address goes by, never shown and never changed.
  public static func newPeopleList(
    titled title: String, identifier: String, people: [PublicKey], createdAt: Int64
  ) -> EventDraft {
    EventDraft(
      kind: PeopleList.followSetKind, content: "",
      tags: [["d", identifier], ["title", title]] + people.map { ["p", $0.hex] }, createdAt: createdAt)
  }

  /// Asks the relays to delete the list, by its address and by the version known. It names nobody: those on a list were
  /// not told of it.
  public static func deletion(ofPeopleList list: Event, createdAt: Int64) -> EventDraft {
    EventDraft(
      kind: 5, content: "", tags: [["e", list.id.hex]] + addressTags(list, seenOn: nil) + [kindTag(list)],
      createdAt: time(createdAt, after: list))
  }
}

/// How a list named somebody before they were taken off it: a tag may hold more than their key, such as the relay another
/// app found them on, and some apps show a list in the order of its tags.
public struct TakenOffList: Sendable, Equatable {
  public let person: PublicKey
  let entries: [Entry]

  struct Entry: Sendable, Equatable {
    let tag: Tag
    /// What stood before it.
    let before: [Tag]
  }

  /// `list`: as it was. Nil when they were not on it.
  public init?(_ person: PublicKey, in list: Event) {
    entries = list.tags.indices.filter { person.isNamed(by: list.tags[$0]) }
      .map { Entry(tag: list.tags[$0], before: Array(list.tags[..<$0])) }
    guard !entries.isEmpty else { return nil }
    self.person = person
  }
}

extension PublicKey {
  fileprivate func isNamed(by tag: Tag) -> Bool { tag.name == "p" && tag.value.flatMap(PublicKey.init(hex:)) == self }
}
