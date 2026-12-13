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
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) {
    base.recordFilterShape(shape, relay: relay, account: account)
  }
  func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> {
    base.filterShapes(relay: relay, account: account)
  }
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) {
    intervals.append(interval.since...interval.until)
  }
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] {
    intervals
  }
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) {}
}

/// A store whose withdrawal cuts every shape of the relay, also those that cannot hold the withdrawn events: the suite
/// must reject it.
private struct OverWithdrawingStore: SyncStore {
  var base = InMemoryStore()

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    base.insert(events, from: relay)
  }
  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) {
    base.recordFilterShape(shape, relay: relay, account: account)
  }
  func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> {
    base.filterShapes(relay: relay, account: account)
  }
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) {
    base.recordCompleted(interval, account: account)
  }
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] {
    base.completedIntervals(relay: relay, shape: shape, account: account)
  }
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) {
    for shape in base.filterShapes(relay: interval.relay, account: account) {
      base.withdrawCompleted(
        CoverageInterval(relay: interval.relay, shape: shape, since: interval.since, until: interval.until),
        account: account)
    }
  }
}

/// A store that keeps one coverage for every account: the suite must reject it.
private struct AccountBlindStore: SyncStore {
  var base = InMemoryStore()
  let anyone = TestSigner(label: "store-account-blind").publicKey

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    base.insert(events, from: relay)
  }
  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) {
    base.recordFilterShape(shape, relay: relay, account: anyone)
  }
  func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> {
    base.filterShapes(relay: relay, account: anyone)
  }
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) {
    base.recordCompleted(interval, account: anyone)
  }
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] {
    base.completedIntervals(relay: relay, shape: shape, account: anyone)
  }
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) {
    base.withdrawCompleted(interval, account: anyone)
  }
}

/// A store whose writes fail: callers see the error.
private struct FailingStore: SyncStore {
  struct WriteFailed: Error {}
  var base = InMemoryStore()

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { throw WriteFailed() }
  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
    throw WriteFailed()
  }
  func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> { [] }
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws { throw WriteFailed() }
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] { [] }
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws { throw WriteFailed() }
}

struct StoreConformanceMutantTests {
  @Test(arguments: ["insert is idempotent", "completed intervals merge per relay and shape"])
  func theSuiteRejectsABrokenStore(_ name: String) {
    var store = ForgetfulStore()
    #expect(throws: StoreConformance.Failure.self) { try StoreConformance.run(name, on: &store) }
  }

  @Test func theSuiteRejectsAStoreWithoutAccountScope() {
    var store = AccountBlindStore()
    #expect(throws: StoreConformance.Failure.self) {
      try StoreConformance.run("coverage is kept per account", on: &store)
    }
  }

  @Test func theSuiteRejectsAWithdrawalThatCutsShapesItCannotConcern() {
    var store = OverWithdrawingStore()
    #expect(throws: StoreConformance.Failure.self) {
      try StoreConformance.run("a withdrawal cuts every shape that may hold its events", on: &store)
    }
  }

  @Test func aFailingWriteReachesTheSuite() {
    var store = FailingStore()
    #expect(throws: FailingStore.WriteFailed.self) { try StoreConformance.run("insert is idempotent", on: &store) }
  }
}
