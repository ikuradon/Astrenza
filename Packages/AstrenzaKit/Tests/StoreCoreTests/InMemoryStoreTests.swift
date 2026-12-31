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

  @Test(arguments: StoreConformance.readStateCaseNames)
  func readStateConformance(_ name: String) throws {
    var store = InMemoryStore()
    try StoreConformance.runReadState(name, on: &store)
  }

  @Test func outboxConformance() throws {
    var store = InMemoryStore()
    try StoreConformance.runOutbox(on: &store)
  }

  /// A store that only wraps another one gets the timeline reads from `events(matching:)`, with the same answers.
  @Test(arguments: StoreConformance.caseNames)
  func theDefaultTimelineReadsConform(_ name: String) throws {
    var store = WrappingStore()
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

/// A store that forwards the protocol requirements it must implement and takes the timeline reads' defaults.
private struct WrappingStore: SyncStore {
  var base = InMemoryStore()

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    base.insert(events, from: relay)
  }
  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func noteSeen(_ ids: [EventID], on relay: RelayURL) { base.noteSeen(ids, on: relay) }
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
    base.withdrawCompleted(interval, account: account)
  }
}

/// Timeline reads with one broken rule each: the suite must reject every one.
struct BrokenTimelineStore: SyncStore {
  enum Mutant: CaseIterable {
    /// Pages from the second below the cursor's, as a time-only cursor would: the rest of a tied second is lost.
    case secondCursor
    /// Orders the posts of one second by the higher id first.
    case tiesReversed
    /// Counts a post as deleted by anyone's deletion.
    case anyonesDeletion
    /// Counts past the cap.
    case uncapped
    /// Counts the posts newer than the marker and ignores the unread range.
    case rangeIgnored
  }

  var base = InMemoryStore()
  let mutant: Mutant

  init(_ mutant: Mutant) { self.mutant = mutant }

  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) -> InsertResult {
    base.insert(events, from: relay)
  }
  func events(matching filter: Filter) -> [Event] { base.events(matching: filter) }
  func event(id: EventID) -> Event? { base.event(id: id) }
  func relays(seen id: EventID) -> Set<RelayURL> { base.relays(seen: id) }
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) {}
  func filterShapes(relay: RelayURL, account: PublicKey) -> Set<FilterShape> { [] }
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) {}
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) -> [ClosedRange<Int64>] { [] }
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) {}

  func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) -> [Event] {
    switch mutant {
    case .secondCursor:
      guard let cursor, !inclusive else { break }
      var moved = filter
      switch direction {
      case .older: moved.until = min(filter.until ?? .max, cursor.createdAt - 1)
      case .newer: moved.since = max(filter.since ?? .min, cursor.createdAt + 1)
      }
      return base.timelinePage(matching: moved, from: nil, direction: direction, inclusive: false, limit: limit)
    case .tiesReversed:
      let page = base.timelinePage(
        matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
      return page.sorted { lhs, rhs in
        lhs.createdAt != rhs.createdAt
          ? (direction == .older) == (lhs.createdAt > rhs.createdAt) : (direction == .older) == (lhs.id > rhs.id)
      }
    default: break
    }
    return base.timelinePage(matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
  }

  func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) -> Int {
    switch mutant {
    case .anyonesDeletion:
      let deleted = Set(
        base.events(matching: Filter(kinds: [5])).flatMap { $0.tags.compactMap { $0.name == "e" ? $0.value : nil } })
      let counted = base.events(matching: filter).filter { event in
        range.contains(TimelineCursor(event)) && !deleted.contains(event.id.hex)
          && (marker == nil && unreadRange == nil || marker.map { TimelineCursor(event).lists(before: $0) } == true
            || unreadRange?.range.contains(TimelineCursor(event)) == true)
      }
      return min(counted.count, max(cap, 0))
    case .uncapped:
      return base.timelineCount(
        matching: filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: .max)
    case .rangeIgnored:
      return base.timelineCount(
        matching: filter, between: range, newerThan: marker, unreadRange: nil, cap: cap)
    default:
      return base.timelineCount(
        matching: filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: cap)
    }
  }
}

/// A read state that never removes a part: an ended range stays.
private struct KeepingReadStateStore: ReadStateStore {
  var base = InMemoryStore()

  mutating func saveReadState(_ state: TimelineReadState, account: PublicKey, timeline: String) {
    let stored = base.readState(account: account, timeline: timeline)
    base.saveReadState(
      TimelineReadState(marker: state.marker ?? stored.marker, unreadRange: state.unreadRange ?? stored.unreadRange),
      account: account, timeline: timeline)
  }

  func readState(account: PublicKey, timeline: String) -> TimelineReadState {
    base.readState(account: account, timeline: timeline)
  }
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

  @Test(arguments: [
    (BrokenTimelineStore.Mutant.secondCursor, "700 posts in one second page with none lost or repeated"),
    (.secondCursor, "a timeline page reads both ways from its cursor"),
    (.tiesReversed, "700 posts in one second page with none lost or repeated"),
    (.tiesReversed, "a timeline page reads both ways from its cursor"),
    (.anyonesDeletion, "a timeline count leaves out only posts their own author deleted"),
    (.uncapped, "a timeline count reads its range, the marker and the unread range, capped"),
    (.rangeIgnored, "a timeline count reads its range, the marker and the unread range, capped"),
  ])
  func theSuiteRejectsABrokenTimelineRead(_ mutant: BrokenTimelineStore.Mutant, _ name: String) {
    var store = BrokenTimelineStore(mutant)
    #expect(throws: StoreConformance.Failure.self) { try StoreConformance.run(name, on: &store) }
  }

  @Test func theSuiteRejectsAReadStateThatKeepsAnEndedRange() {
    var store = KeepingReadStateStore()
    #expect(throws: StoreConformance.Failure.self) {
      try StoreConformance.runReadState("the unread range is removed when it ends", on: &store)
    }
  }
}
