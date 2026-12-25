import NostrKit

extension EventStore {
  /// The lists of people this account has (`PeopleList`), of each the newest version: without those it asked to delete
  /// since then (NIP-09). A relay may go on sending one, and the store applies no deletion by itself.
  public func peopleLists(of owner: PublicKey) throws -> [PeopleList] {
    var newest: [EventCoordinate: PeopleList] = [:]
    for event in try events(matching: Filter(authors: [owner], kinds: PeopleList.kinds)) {
      guard let list = PeopleList(event: event) else { continue }
      if let other = newest[list.address], !ReplaceableKey.replaces(event, other.event) { continue }
      newest[list.address] = list
    }
    let deleted = try deletedLists(among: Array(newest.values), of: owner)
    return newest.values.filter { !deleted.contains($0.address) }
  }

  /// A deletion counts by the list's address for every version up to its own time, and by an id for that version.
  private func deletedLists(among lists: [PeopleList], of owner: PublicKey) throws -> Set<EventCoordinate> {
    guard !lists.isEmpty else { return [] }
    let asked = [("a", lists.map(\.address.description)), ("e", lists.map(\.event.id.hex))]
    let deletions = try asked.flatMap { name, values in
      try events(matching: Filter(authors: [owner], kinds: [5], tagValues: [name: values]))
    }
    return Set(
      lists.filter { list in
        deletions.contains { deletion in
          deletion.tags.contains { tag in
            tag.name == "a" && tag.value == list.address.description && deletion.createdAt >= list.event.createdAt
              || tag.name == "e" && tag.value == list.event.id.hex
          }
        }
      }.map(\.address))
  }
}
