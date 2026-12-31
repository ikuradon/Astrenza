import NostrKit
import RelayCore

/// The store protocols in memory, for the world loop and tests on every platform (decision 0002, harness rules).
public struct InMemoryStore: SyncStore, ReadStateStore, Sendable {
  private var byID: [EventID: Event] = [:]
  /// The posts stored deletion requests name, with their authors (`TimelineReads.deletionTargets`). Kind 5 is never
  /// replaced or evicted here; only a discarded one goes (`remove`).
  private var deletionTargets: [EventID: Set<PublicKey>] = [:]
  private var readStates: [ReadStateKey: TimelineReadState] = [:]
  var outboxEntries: [EventID: OutboxEntry] = [:]
  /// The entries in the order they were stored.
  var outboxOrder: [EventID] = []
  var delivered: [PublicKey: [EventID: Delivery]] = [:]
  private var replaceable: [ReplaceableKey: EventID] = [:]
  private var seen: [EventID: Set<RelayURL>] = [:]
  private var shapes: [CoverageKey: Set<FilterShape>] = [:]
  private var coverage: [CoverageKey: [FilterShape: [ClosedRange<Int64>]]] = [:]

  struct CoverageKey: Hashable, Sendable {
    let account: PublicKey
    let relay: RelayURL
  }

  /// The timeline name by its bytes, as the GRDB store's key compares it.
  struct ReadStateKey: Hashable, Sendable {
    let account: PublicKey
    let timeline: [UInt8]
  }

  public init() {}

  public var count: Int { byID.count }

  public mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    var result = InsertResult()
    for verified in events {
      let event = verified.event
      if let relay { seen[event.id, default: []].insert(relay) }
      if byID[event.id] != nil {
        result.duplicates.append(event.id)
        continue
      }
      if let key = ReplaceableKey(event) {
        if let storedID = replaceable[key], let stored = byID[storedID] {
          guard ReplaceableKey.replaces(event, stored) else {
            result.superseded.append(event.id)
            continue
          }
          byID[storedID] = nil
          result.superseded.append(storedID)
        }
        replaceable[key] = event.id
      }
      byID[event.id] = event
      for (target, authors) in TimelineReads.deletionTargets([event]) {
        deletionTargets[target, default: []].formUnion(authors)
      }
      result.inserted.append(event.id)
    }
    return result
  }

  public mutating func noteSeen(_ ids: [EventID], on relay: RelayURL) {
    for id in ids where byID[id] != nil { seen[id, default: []].insert(relay) }
  }

  /// An event leaves the store with everything stored about it (the outbox takes it back).
  mutating func remove(_ id: EventID) {
    guard let event = byID.removeValue(forKey: id) else { return }
    seen[id] = nil
    if let key = ReplaceableKey(event) { replaceable[key] = nil }
    if event.kind == 5 { deletionTargets = TimelineReads.deletionTargets(byID.values.filter { $0.kind == 5 }) }
  }

  public func events(matching filter: Filter) -> [Event] {
    let matching = byID.values.filter(filter.matches).sorted(by: Event.listedBefore)
    return Array(matching.prefix(filter.limit ?? .max))
  }

  public func event(id: EventID) -> Event? { byID[id] }

  public func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) -> [Event] {
    byID.values.timelinePage(matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
  }

  public func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) -> Int {
    byID.values.lazy.filter { deletionTargets[$0.id]?.contains($0.pubkey) != true }
      .timelineCount(matching: filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: cap)
  }

  public func relays(seen id: EventID) -> Set<RelayURL> { seen[id] ?? [] }

  public mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) {
    shapes[CoverageKey(account: account, relay: relay), default: []].insert(shape)
  }

  public func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> {
    shapes[CoverageKey(account: account, relay: relay)] ?? []
  }

  public mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) {
    guard interval.since <= interval.until else { return }
    let key = CoverageKey(account: account, relay: interval.relay)
    var ranges = coverage[key, default: [:]][interval.shape, default: []]
    ranges.append(interval.since...interval.until)
    coverage[key, default: [:]][interval.shape] = ClosedRange.merged(ranges)
  }

  public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] {
    coverage[CoverageKey(account: account, relay: relay)]?[shape] ?? []
  }

  public mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) {
    guard interval.since <= interval.until else { return }
    let key = CoverageKey(account: account, relay: interval.relay)
    for (shape, ranges) in coverage[key] ?? [:] where shape.mayShareEvents(with: interval.shape) {
      coverage[key]?[shape] = ClosedRange.cutting(interval.since...interval.until, from: ranges)
    }
  }
}

extension InMemoryStore {
  public mutating func saveReadState(_ state: TimelineReadState, account: PublicKey, timeline: String) {
    readStates[ReadStateKey(account: account, timeline: Array(timeline.utf8))] = state
  }

  public func readState(account: PublicKey, timeline: String) -> TimelineReadState {
    readStates[ReadStateKey(account: account, timeline: Array(timeline.utf8))] ?? TimelineReadState()
  }
}
