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
    let deleted = try deleted(among: newest.values.map(\.event))
    return newest.values.filter { !deleted.contains($0.event.id) }
  }

  /// Those of these addressable events that their authors asked to delete since they wrote them (NIP-09). A deletion
  /// counts by the address for every version up to its own time, and by an id for that version.
  public func deleted(among events: [Event]) throws -> Set<EventID> {
    guard !events.isEmpty else { return [] }
    let addresses = Dictionary(
      events.map { event in
        let identifier = event.tags.first { $0.name == "d" }?.value ?? ""
        return (event.id, EventCoordinate(kind: event.kind, pubkey: event.pubkey, identifier: identifier).description)
      }
    ) { first, _ in first }
    let asked = [("a", Set(addresses.values).sorted()), ("e", events.map(\.id.hex))]
    let authors = Set(events.map(\.pubkey)).sorted()
    let deletions = try asked.flatMap { name, values in
      try self.events(matching: Filter(authors: authors, kinds: [5], tagValues: [name: values]))
    }
    return Set(
      events.filter { event in
        deletions.contains { deletion in
          deletion.pubkey == event.pubkey
            && deletion.tags.contains { tag in
              tag.name == "a" && tag.value == addresses[event.id] && deletion.createdAt >= event.createdAt
                || tag.name == "e" && tag.value == event.id.hex
            }
        }
      }.map(\.id))
  }
}
