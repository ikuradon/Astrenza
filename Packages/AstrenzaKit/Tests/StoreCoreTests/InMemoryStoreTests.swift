import NostrKit
import NostrTestSupport
import RelayCore
import StoreConformance
import Testing

@testable import StoreCore

struct InMemoryStoreTests {
  @Test(arguments: StoreConformance.caseNames)
  func conformance(_ name: String) throws {
    var store = InMemoryStore()
    try StoreConformance.run(name, on: &store)
  }

  @Test func theConformanceSuiteKeepsTheStoreItRan() throws {
    var store = InMemoryStore()
    try StoreConformance.run("insert is idempotent", on: &store)
    #expect(store.count == 2)
  }

  @Test func unverifiedEventsCannotBeInserted() {
    let signer = TestSigner(label: "store-unverified")
    let good = signer.sign(createdAt: 1, kind: 1, content: "fine")
    let forged = Event(
      id: good.id, pubkey: good.pubkey, createdAt: good.createdAt, kind: 1, tags: [], content: "changed", sig: good.sig)
    #expect(VerifiedEvent(verifying: good) != nil)
    #expect(VerifiedEvent(verifying: forged) == nil)
  }

  @Test func rangesMerge() {
    #expect(ClosedRange<Int64>.merged([5...6, 1...2, 3...3, 8...9]) == [1...3, 5...6, 8...9])
    #expect(ClosedRange<Int64>.merged([1...10, 2...3]) == [1...10])
    #expect(ClosedRange<Int64>.merged([]).isEmpty)
  }
}

/// A store that forgets duplicates and never merges coverage: the suite must reject it.
private struct ForgetfulStore: SyncStore {
  var base = InMemoryStore()
  var intervals: [ClosedRange<Int64>] = []

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    var result = base.insert(events, from: relay)
    result.inserted += result.duplicates
    result.duplicates = []
    return result
  }

  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL) { base.recordFilterShape(shape, relay: relay) }
  func filterShapes(relay: RelayURL) -> Set<FilterShape> { base.filterShapes(relay: relay) }
  mutating func recordCompleted(_ interval: CoverageInterval) { intervals.append(interval.since...interval.until) }
  func completedIntervals(relay: RelayURL, shape: FilterShape) -> [ClosedRange<Int64>] { intervals }
}

struct StoreConformanceMutantTests {
  @Test(arguments: ["insert is idempotent", "completed intervals merge per relay and shape"])
  func theSuiteRejectsABrokenStore(_ name: String) {
    var store = ForgetfulStore()
    #expect(throws: StoreConformance.Failure.self) { try StoreConformance.run(name, on: &store) }
  }
}
