#if DEBUG
  import NostrKit
  import RelayCore
  import StoreCore
  import Synchronization

  /// A store in memory over synthetic events (`EventStore`), shared by the fixture's sync and the Home timeline.
  final class FixtureEventStore: EventStore, Sendable {
    private let stored: Mutex<[Event]>
    /// What only the relays have, until they are asked for the account's lists of people.
    private let keptBack = Mutex<[Event]>([])

    init(_ events: [Event]) { stored = Mutex(events) }

    func add(_ events: [Event]) { stored.withLock { $0 += events } }

    func keepBack(_ events: [Event]) { keptBack.withLock { $0 += events } }

    func takeKeptBack() -> [Event] {
      keptBack.withLock { events in
        defer { events = [] }
        return events
      }
    }

    func remove(_ id: EventID) { stored.withLock { $0.removeAll { $0.id == id } } }

    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }

    func events(matching filter: Filter) throws -> [Event] {
      let matching = stored.withLock { $0.filter(filter.matches) }.sorted(by: Event.listedBefore)
      return filter.limit.map { Array(matching.prefix($0)) } ?? matching
    }

    func event(id: EventID) throws -> Event? { stored.withLock { $0.first { $0.id == id } } }

    /// What others wrote came from the first fixture relay.
    func relays(seen id: EventID) throws -> Set<RelayURL> {
      guard let event = try event(id: id), event.pubkey != FixtureData.writerKey.publicKey else { return [] }
      return [FixtureData.relays[0]]
    }

    /// The relays find a post by its words.
    func sent(_ ids: [EventID], as sent: SentFilter) throws -> Set<EventID> {
      let words = sent.search?.shape.search
      return Set(
        try ids.compactMap { try event(id: $0) }.filter { event in
          guard let words else { return try !relays(seen: event.id).isDisjoint(with: sent.relays) }
          return event.content.localizedCaseInsensitiveContains(words)
        }
        .map(\.id))
    }
  }
#endif
