import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Synchronization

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
  public var learnedLimits: (any LearnedLimitsPersistence)?
  /// NIP-05 lookups run at once at most.
  public var nip05Concurrency = 4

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

  /// URLSession WebSockets, NIP-11 and NIP-05, the system clocks and real timers.
  public static func live(store: GRDBStore, userAgent: String = RelayPoolConfiguration(seed: 0).userAgent)
    -> SyncEnvironment
  {
    let clock = SystemMonotonicClock()
    return SyncEnvironment(
      transport: URLSessionTransport(), informationFetcher: URLSessionInformationFetcher(userAgent: userAgent),
      timerHost: TaskTimerHost(clock: clock), monotonicClock: clock, wallClock: SystemWallClock(), store: store,
      nip05: URLSessionNIP05Resolver(userAgent: userAgent))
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

  /// Events whose writes fail (tests: a full disk, a broken batch).
  private var failing: Set<EventID> = []

  struct WriteFailed: Error {}

  func failWrites(of ids: Set<EventID>) {
    failing = ids
  }

  func store(_ events: [VerifiedEvent], from relay: RelayURL) throws {
    batches += 1
    if events.contains(where: { failing.contains($0.id) }) { throw WriteFailed() }
    _ = try store.insert(events, from: relay)
  }

  /// What one retention slot did.
  struct RetentionOutcome: Sendable {
    let report: RetentionReport
    let swept: Int
    let coverage: CoverageSnapshot
  }

  /// One retention slot: eviction (coverage shrinks with it), the `event_seen` compaction sweep, and the coverage read
  /// back as retention left it, with no write in between.
  func runRetention(
    _ policy: RetentionPolicy, account: PublicKey, relays: [RelayURL], kinds: [Int]
  ) throws -> RetentionOutcome {
    let report = try store.evict(policy)
    let swept = try store.compactSeenRecords()
    let coverage = try CoverageSnapshot.load(from: store, account: account, relays: relays, kinds: kinds)
    return RetentionOutcome(report: report, swept: swept, coverage: coverage)
  }
}

/// Forwards the pool's output to the shell, which is created after the pool it owns.
final class PoolOutputForwarder: RelayPoolOutput {
  private let target = Mutex<(@Sendable ([PoolEvent]) async -> Void)?>(nil)

  func connect(_ receive: @escaping @Sendable ([PoolEvent]) async -> Void) {
    target.withLock { $0 = receive }
  }

  func receive(_ events: [PoolEvent]) async {
    let receive = target.withLock { $0 }
    await receive?(events)
  }
}
