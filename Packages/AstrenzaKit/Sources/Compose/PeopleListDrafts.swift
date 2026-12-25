import NostrCrypto
import NostrKit

extension EventDraft {
  /// A list of people (NIP-51) with one person more or less: nil when that changes nothing. `list`: the newest one, which
  /// the new one replaces as a whole, so everything else in it stays as it is: the order, tags of any other kind, and the
  /// content, where its private part is. It is always later than `list`, as a follow list is (`followList`).
  public static func peopleList(
    _ list: Event, with person: PublicKey, _ isIn: Bool, createdAt: Int64
  ) -> EventDraft? {
    func names(_ tag: Tag) -> Bool { tag.name == "p" && tag.value.flatMap(PublicKey.init(hex:)) == person }
    guard list.tags.contains(where: names) != isIn else { return nil }
    return EventDraft(
      kind: list.kind, content: list.content,
      tags: isIn ? list.tags + [["p", person.hex]] : list.tags.filter { !names($0) },
      createdAt: time(createdAt, after: list))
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
