#if DEBUG
  import NostrKit
  import RelayCore
  import StoreCore
  import Synchronization

  /// A store in memory over synthetic events (`EventStore`), shared by the fixture's sync and the Home timeline.
  final class FixtureEventStore: EventStore, Sendable {
    private let stored: Mutex<[Event]>

    init(_ events: [Event]) { stored = Mutex(events) }

    func add(_ events: [Event]) { stored.withLock { $0 += events } }

    func remove(_ id: EventID) { stored.withLock { $0.removeAll { $0.id == id } } }

    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }

    func events(matching filter: Filter) throws -> [Event] {
      let matching = stored.withLock { $0.filter(filter.matches) }.sorted(by: Event.listedBefore)
      return filter.limit.map { Array(matching.prefix($0)) } ?? matching
    }

    func event(id: EventID) throws -> Event? { stored.withLock { $0.first { $0.id == id } } }

    func relays(seen id: EventID) throws -> Set<RelayURL> { [] }
  }
#endif
