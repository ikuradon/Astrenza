import NostrCrypto
import NostrKit

extension EventDraft {
  /// The account's follow list (NIP-02, kind 3) with one person more or less: nil when that changes nothing. `list`:
  /// the newest one, which the new one replaces as a whole, so everything else in it stays as it is: the order, names
  /// and relays of the others, tags of any other kind, and the content, where old apps keep the relays. Nil for an
  /// account that has none yet.
  ///
  /// It is always later than `list`, also when that was written by a device whose clock is ahead: relays keep only the
  /// later one.
  public static func followList(
    _ list: Event?, following person: PublicKey, _ follows: Bool, createdAt: Int64
  ) -> EventDraft? {
    func names(_ tag: Tag) -> Bool { tag.name == "p" && tag.value.flatMap(PublicKey.init(hex:)) == person }
    let tags = list?.tags ?? []
    guard tags.contains(where: names) != follows else { return nil }
    return EventDraft(
      kind: RelayLists.contactListKind, content: list?.content ?? "",
      tags: follows ? tags + [["p", person.hex]] : tags.filter { !names($0) },
      createdAt: time(createdAt, after: list))
  }

  /// Later than the event it replaces.
  static func time(_ createdAt: Int64, after newest: Event?) -> Int64 {
    let (later, overflows) = (newest?.createdAt ?? 0).addingReportingOverflow(1)
    return overflows ? createdAt : max(createdAt, later)
  }
}
