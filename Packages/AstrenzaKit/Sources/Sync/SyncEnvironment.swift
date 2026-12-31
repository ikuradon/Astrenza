import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// Everything the sync shell does I/O or reads time through. Production: `live`; tests: the fake transport, manual
/// clocks and timers, an in-memory GRDB store and a fake NIP-05 resolver.
public struct SyncEnvironment: Sendable {
  public var transport: any WebSocketTransport
  public var informationFetcher: any RelayInformationFetcher
  /// One host for the pool's timers and the shell's (the sync machine's range limits, discovery's NIP-05 deadline).
  public var timerHost: any TimerHost
  public var monotonicClock: any MonotonicClock
  public var wallClock: any WallClock
  public var store: GRDBStore
  public var nip05: any NIP05Resolving
  /// Where the pool keeps learned relay limits; nil keeps them in `store` (`StoredLearnedLimits`).
  public var learnedLimits: (any LearnedLimitsPersistence)?
  /// Counts what the relays send and are sent (docs/spec.md, "Data use").
  public var meter: DataUseMeter?
  /// How often the app connected to each relay lately, for all its pools. Nil: this account's pool on its own.
  public var ledger: SharedConnectionLedger?
  /// Low Power Mode is on: fewer relays are read (`NetworkBudget`), and the daily look waits.
  public var savesPower: @Sendable () -> Bool = { false }
  /// NIP-05 lookups run at once at most.
  public var nip05Concurrency = 4
  /// Authors per store query when discovery reads the stored lists of the follows (well under SQLite's bound
  /// parameters).
  public var knownListChunk = 500

  public init(
    transport: any WebSocketTransport, informationFetcher: any RelayInformationFetcher, timerHost: any TimerHost,
    monotonicClock: any MonotonicClock, wallClock: any WallClock, store: GRDBStore, nip05: any NIP05Resolving,
    learnedLimits: (any LearnedLimitsPersistence)? = nil
  ) {
    self.transport = transport
    self.informationFetcher = informationFetcher
    self.timerHost = timerHost
    self.monotonicClock = monotonicClock
    self.wallClock = wallClock
    self.store = store
    self.nip05 = nip05
    self.learnedLimits = learnedLimits
  }

  /// URLSession WebSockets, NIP-11 and NIP-05, the system clocks and real timers. `pages`: what the relays say of
  /// themselves, asked for the whole app together. Nil: each sync asks for itself.
  public static func live(
    store: GRDBStore, userAgent: String = RelayPoolConfiguration(seed: 0).userAgent, meter: DataUseMeter? = nil,
    ledger: SharedConnectionLedger? = nil, pages: RelayPages? = nil
  ) -> SyncEnvironment {
    let clock = SystemMonotonicClock()
    var environment = SyncEnvironment(
      transport: URLSessionTransport(),
      informationFetcher: pages ?? URLSessionInformationFetcher(userAgent: userAgent, meter: meter),
      timerHost: TaskTimerHost(clock: clock), monotonicClock: clock, wallClock: SystemWallClock(), store: store,
      nip05: URLSessionNIP05Resolver(userAgent: userAgent, meter: meter))
    environment.meter = meter
    environment.ledger = ledger
    environment.savesPower = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    return environment
  }
}

/// The store side of the shell: the pool's event writes and retention go through this one actor, so retention never
/// runs while a batch of events is being written, and no batch is written while retention runs (decision 0002, M2b-4
/// review: retention is serialized with ingest; the sync machine serializes it with paging).
actor StoreWriter: PoolEventStore {
  let store: GRDBStore
  /// Batches written, for tests.
  private(set) var batches = 0

  init(store: GRDBStore) {
    self.store = store
  }

  /// The most relay records one retention slot's sweep removes; the next slot goes on.
  var sweepLimit = GRDBStore.compactionLimit

  func setSweepLimit(_ limit: Int) {
    sweepLimit = limit
  }

  /// Tests: awaited before each sweep, to hold it.
  private var beforeSweep: (@Sendable () async -> Void)?

  func holdSweeps(with hook: @escaping @Sendable () async -> Void) {
    beforeSweep = hook
  }

  /// Tests: awaited before each eviction, to hold it.
  private var beforeEviction: (@Sendable () async -> Void)?

  func holdEvictions(with hook: @escaping @Sendable () async -> Void) {
    beforeEviction = hook
  }

  /// Events whose writes fail (tests: a full disk, a broken batch).
  private var failing: Set<EventID> = []

  struct WriteFailed: Error {}

  func failWrites(of ids: Set<EventID>) {
    failing = ids
  }

  /// The search of the timeline in Home's place, and what the ids of its requests start with.
  private var search: (search: TimelineSearch, prefix: String)?

  /// What these requests bring from now on is noted as found for the search. `nil`: no search is shown.
  func note(_ search: TimelineSearch?, for prefix: String) { self.search = search.map { ($0, prefix) } }

  func store(_ events: [VerifiedEvent], from relay: RelayURL, for requests: [RequestID]) throws -> Int {
    batches += 1
    if events.contains(where: { failing.contains($0.id) }) { throw WriteFailed() }
    let result = try insert(events, from: relay, for: requests)
    if requests.contains(where: DailyLook.isRequest) { noteFinds(events, result, from: relay) }
    announce(events.map(\.event), result, from: relay)
    return result.inserted.count
  }

  /// The posts daily looks brought that were new to the store, until one is done. A batch that holds one of its answers
  /// may hold others of the relay's: they say as much.
  private var finds: [LearnedRelays.Find] = []

  private func noteFinds(_ events: [VerifiedEvent], _ result: InsertResult, from relay: RelayURL) {
    let new = Set(result.inserted)
    finds += events.lazy.map(\.event).filter { new.contains($0.id) && DailyLook.postKinds.contains($0.kind) }
      .map { LearnedRelays.Find(id: $0.id, author: $0.pubkey, createdAt: $0.createdAt, relay: relay) }
  }

  /// The relay has these, too, and sent none of them (NIP-77). Without that a relay would be learned for somebody whose
  /// own relays had the posts all along.
  func noteSeen(_ ids: [EventID], on relay: RelayURL) { try? store.noteSeen(ids, on: relay) }

  func takeFinds() -> [LearnedRelays.Find] {
    defer { finds = [] }
    return finds
  }

  private func insert(
    _ events: [VerifiedEvent], from relay: RelayURL, for requests: [RequestID]
  ) throws -> InsertResult {
    guard let search else { return try store.insert(events, from: relay) }
    let found = zip(events, requests).filter { $1.raw.hasPrefix(search.prefix) }.map(\.0.id)
    guard !found.isEmpty else { return try store.insert(events, from: relay) }
    return try store.insert(events, from: relay, noting: found, for: search.search)
  }

  /// The events of a batch that were inserted, to every subscriber; to one that is about the relay they came from, the
  /// posts stored before as well: they belong to its timeline only from now on. Not what has ended: no timeline lists
  /// it. An empty batch would be a mark.
  private func announce(_ events: [Event], _ result: InsertResult, from relay: RelayURL? = nil) {
    let inserted = Set(result.inserted)
    let events = result.ended.isEmpty ? events : events.filter { !result.ended.contains($0.id) }
    let stored = events.filter { inserted.contains($0.id) }
    for subscriber in storedSubscribers.values {
      let isAbout = relay.map(subscriber.seenOn.contains) ?? false
      let told = isAbout ? events.filter { inserted.contains($0.id) || PostFilter.kinds.contains($0.kind) } : stored
      if !told.isEmpty { subscriber.stream.yield(told) }
    }
    tellQueries(stored)
  }

  /// What another writer of the account's store wrote, as if it was written here (`Sync.tell(stored:)`).
  func tell(_ stored: [Event]) {
    guard !stored.isEmpty else { return }
    for subscriber in storedSubscribers.values { subscriber.stream.yield(stored) }
    tellQueries(stored)
  }

  private func tellQueries(_ stored: [Event]) {
    guard !stored.isEmpty else { return }
    for number in queryFeeds.keys.sorted() {
      guard let filter = queryFeeds[number]?.filter else { continue }
      let matching = stored.filter(filter.matches)
      if !matching.isEmpty { send(.stored(matching), to: number) }
    }
  }

  /// Stores an event the account wrote with its outbox entry, in one transaction (`OutboxStore`), and announces it like
  /// a relay's.
  func store(_ event: VerifiedEvent, outbox entry: OutboxEntry, dropping: [EventID]) throws {
    if failing.contains(event.id) { throw WriteFailed() }
    announce([event.event], try store.insert(event, outbox: entry, dropping: dropping))
  }

  func saveOutbox(_ entry: OutboxEntry) throws { try store.saveOutbox(entry) }

  func removeOutbox(_ id: EventID) throws { try store.removeOutbox(id) }

  func keep(_ delivery: Delivery, account: PublicKey) throws { try store.keep(delivery, account: account) }

  /// Takes events back that no relay holds, and tells the timelines with a deletion that names them (`deletion`, never
  /// stored): they remove a post for the same reason as when a relay's deletion of it is stored.
  func discardOutbox(_ ids: [EventID], deletion: Event) throws {
    try store.discardOutbox(ids)
    for subscriber in storedSubscribers.values { subscriber.stream.yield([deletion]) }
  }

  /// Tests: a pool write without the pool.
  func storeForTest(_ events: [VerifiedEvent], from relay: RelayURL) {
    _ = try? store(events, from: relay, for: [])
  }

  private struct StoredSubscriber {
    let stream: AsyncStream<[Event]>.Continuation
    let seenOn: Set<RelayURL>
  }

  private var storedSubscribers: [Int: StoredSubscriber] = [:]
  private var nextStoredSubscriber = 0
  /// Refresh marks sent (`markRefreshEnded`): the number of the last one.
  private var marksSent = 0

  /// Every batch of events the store inserted from now on (not duplicates or superseded replaceable events), in write
  /// order: what a timeline materializes after its first page (decision 0002, M2b-6b). `seenOn`: also what was stored
  /// already, each time one of these relays sends it.
  func storedEvents(seenOn: Set<RelayURL> = []) -> AsyncStream<[Event]> {
    let (stream, continuation) = AsyncStream.makeStream(of: [Event].self)
    nextStoredSubscriber += 1
    let number = nextStoredSubscriber
    storedSubscribers[number] = StoredSubscriber(stream: continuation, seenOn: seenOn)
    continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribeStored(number) } }
    return stream
  }

  /// `storedEvents()`, and the number of refresh marks sent before it: the n-th empty batch it lists is mark
  /// `marksBefore + n`.
  func storedEventsCountingMarks(seenOn: Set<RelayURL> = []) -> StoredEvents {
    StoredEvents(events: storedEvents(seenOn: seenOn), marksBefore: marksSent)
  }

  /// Pull-to-refresh: an empty batch to every `storedEvents()` subscriber, after every batch stored before it. A
  /// resume ends when the sync handles the relays' end of their pages, which the pool reports only after it stored the
  /// events before it (`IngestPipeline`), so a timeline that reads up to this mark has every batch the refresh stored.
  /// Returns the mark's number (from 1 over the writer's life), so a timeline waits for its own mark, not another's.
  @discardableResult func markRefreshEnded() -> Int {
    marksSent += 1
    for subscriber in storedSubscribers.values { subscriber.stream.yield([]) }
    return marksSent
  }

  private func unsubscribeStored(_ number: Int) {
    storedSubscribers[number] = nil
  }

  /// A query stream's updates after its local read (`Sync.query`): the events of each batch written that match its
  /// filter (none without one), and its end. Held from the subscription until the local read went out, so the stream
  /// starts with it; the end follows every batch written before it, since the pool reports a request's end only after
  /// it stored the events before it.
  private struct QueryFeed {
    let filter: Filter?
    let continuation: AsyncStream<QueryUpdate>.Continuation
    var held: [QueryUpdate]? = []
  }

  private var queryFeeds: [Int: QueryFeed] = [:]

  /// The query streams subscribed (tests: a terminated stream leaves none behind).
  var queryFeedCount: Int { queryFeeds.count }

  /// Subscribes a query stream before its local read: a batch written between the two is in both, never in neither.
  func addQueryFeed(_ number: Int, matching filter: Filter?, _ continuation: AsyncStream<QueryUpdate>.Continuation) {
    queryFeeds[number] = QueryFeed(filter: filter, continuation: continuation)
  }

  /// The local read went out: what was held follows it, and later updates go out as they come.
  func releaseQueryFeed(_ number: Int) {
    guard let held = queryFeeds[number]?.held else { return }
    queryFeeds[number]?.held = nil
    for update in held { queryFeeds[number]?.continuation.yield(update) }
  }

  func endQueryFeed(_ number: Int, _ end: QueryEnd) {
    send(.ended(end), to: number)
  }

  func sendAnswered(_ answers: RelayAnswers, to number: Int) {
    send(.answered(answers), to: number)
  }

  func sendFound(_ events: [Event], to number: Int) {
    send(.found(events), to: number)
  }

  func removeQueryFeed(_ number: Int) {
    queryFeeds[number] = nil
  }

  /// `Sync.stop()`: every query stream ends.
  func finishQueryFeeds() {
    let feeds = queryFeeds
    queryFeeds = [:]
    for number in feeds.keys.sorted() { feeds[number]?.continuation.finish() }
  }

  private func send(_ update: QueryUpdate, to number: Int) {
    guard queryFeeds[number] != nil else { return }
    if queryFeeds[number]?.held != nil {
      queryFeeds[number]?.held?.append(update)
    } else {
      queryFeeds[number]?.continuation.yield(update)
    }
  }

  /// What an eviction did, and the coverage it left.
  struct EvictionOutcome: Sendable {
    let report: RetentionReport
    /// The coverage as eviction left it, read back in the eviction's transaction: a relay that could not be read has
    /// none.
    let coverage: CoverageSnapshot
    /// The relays whose coverage could not be read back, and why.
    let unreadable: [RelayURL: String]
  }

  struct StoreFailure: Error, Hashable {
    let description: String
  }

  /// Eviction (coverage shrinks with it) and the coverage read back, in one transaction: the read sees exactly what the
  /// eviction left, and no write comes in between. Throws only when that transaction failed, and then nothing changed.
  func evict(
    _ policy: RetentionPolicy, account: PublicKey, relays: [RelayURL], kinds: [Int]
  ) async throws -> EvictionOutcome {
    if let beforeEviction { await beforeEviction() }
    let (report, readBack) = try store.evict(policy) { coverage in
      CoverageSnapshot.load(of: relays, kinds: kinds) {
        try coverage.storedCoverage(account: account, relays: relays)
      }
    }
    return EvictionOutcome(report: report, coverage: readBack.0, unreadable: readBack.unreadable)
  }

  /// The most relay records one retention slot's sweep looks at; the next slot goes on after the last one.
  var sweepScanLimit = GRDBStore.compactionScanLimit
  /// Where the next sweep goes on (nil: from the start). In memory only: after a relaunch the sweep starts over.
  private var sweepCursor: GRDBStore.SeenRecordKey?

  func setSweepScanLimit(_ limit: Int) {
    sweepScanLimit = limit
  }

  /// The `event_seen` compaction sweep in its own short transaction: it looks at no more than `sweepScanLimit` rows
  /// from where the last one stopped and removes at most `sweepLimit`.
  func sweep() async -> Result<Int, StoreFailure> {
    if let beforeSweep { await beforeSweep() }
    do {
      let sweep = try store.sweepSeenRecords(after: sweepCursor, limit: sweepLimit, scanLimit: sweepScanLimit)
      sweepCursor = sweep.next
      return .success(sweep.removed)
    } catch {
      return .failure(StoreFailure(description: "\(error)"))
    }
  }
}

extension CoverageSnapshot {
  /// The stored coverage of the relays, from one read of the store. A relay with a stored shape that does not decode gets
  /// none, which only fetches more, and is returned with the reason; so are all of them when the read fails.
  static func load(
    of relays: [RelayURL], kinds: [Int], from read: () throws -> StoredCoverage
  ) -> (CoverageSnapshot, unreadable: [RelayURL: String]) {
    var snapshot = CoverageSnapshot(kinds: kinds)
    do {
      let stored = try read()
      for interval in stored.intervals { snapshot.record(interval) }
      for (relay, cut) in stored.cuts { snapshot.takeCut(cut, on: relay) }
      return (snapshot, stored.unreadable)
    } catch {
      return (snapshot, Dictionary(uniqueKeysWithValues: Set(relays).map { ($0, "\(error)") }))
    }
  }
}
