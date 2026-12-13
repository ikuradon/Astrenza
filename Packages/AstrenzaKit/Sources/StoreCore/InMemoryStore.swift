import NostrKit
import RelayCore

/// The store protocols in memory, for the world loop and tests on every platform (decision 0002, harness rules).
public struct InMemoryStore: SyncStore, Sendable {
  private var byID: [EventID: Event] = [:]
  private var replaceable: [ReplaceableKey: EventID] = [:]
  private var seen: [EventID: Set<RelayURL>] = [:]
  private var shapes: [CoverageKey: Set<FilterShape>] = [:]
  private var coverage: [CoverageKey: [FilterShape: [ClosedRange<Int64>]]] = [:]

  struct CoverageKey: Hashable, Sendable {
    let account: PublicKey
    let relay: RelayURL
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
      result.inserted.append(event.id)
    }
    return result
  }

  public func events(matching filter: Filter) -> [Event] {
    let matching = byID.values.filter(filter.matches).sorted(by: Event.listedBefore)
    return Array(matching.prefix(filter.limit ?? .max))
  }

  public func event(id: EventID) -> Event? { byID[id] }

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
