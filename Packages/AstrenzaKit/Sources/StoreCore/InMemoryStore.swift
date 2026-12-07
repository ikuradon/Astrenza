import NostrKit
import RelayCore

/// The store protocols in memory, for the world loop and tests on every platform (decision 0002, harness rules).
public struct InMemoryStore: SyncStore, Sendable {
  private var byID: [EventID: Event] = [:]
  private var replaceable: [ReplaceableKey: EventID] = [:]
  private var seen: [EventID: Set<RelayURL>] = [:]
  private var shapes: [RelayURL: Set<FilterShape>] = [:]
  private var coverage: [RelayURL: [FilterShape: [ClosedRange<Int64>]]] = [:]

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
    let matching = byID.values.filter(filter.matches).sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    return Array(matching.prefix(filter.limit ?? .max))
  }

  public func event(id: EventID) -> Event? { byID[id] }

  public func relays(seen id: EventID) -> Set<RelayURL> { seen[id] ?? [] }

  public mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL) {
    shapes[relay, default: []].insert(shape)
  }

  public func filterShapes(relay: RelayURL) -> Set<FilterShape> { shapes[relay] ?? [] }

  public mutating func recordCompleted(_ interval: CoverageInterval) {
    guard interval.since <= interval.until else { return }
    var ranges = coverage[interval.relay, default: [:]][interval.shape, default: []]
    ranges.append(interval.since...interval.until)
    coverage[interval.relay, default: [:]][interval.shape] = ClosedRange.merged(ranges)
  }

  public func completedIntervals(relay: RelayURL, shape: FilterShape) -> [ClosedRange<Int64>] {
    coverage[relay]?[shape] ?? []
  }
}
