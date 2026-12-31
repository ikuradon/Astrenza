import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Synchronization

/// Records the pool's output in order.
public actor RecordingOutput: RelayPoolOutput {
  public private(set) var events: [PoolEvent] = []

  public init() {}

  public func receive(_ events: [PoolEvent]) {
    self.events += events
  }
}

/// NIP-11 documents by relay; a relay without one fails the fetch. Counts fetches.
public final class FakeInformationFetcher: RelayInformationFetcher, Sendable {
  public struct Unavailable: Error {}

  private let state = Mutex<(documents: [RelayURL: RelayInformationDocument], fetches: [RelayURL])>(([:], []))

  public init(_ documents: [RelayURL: RelayInformationDocument] = [:]) {
    state.withLock { $0.documents = documents }
  }

  public func set(_ document: RelayInformationDocument?, for relay: RelayURL) {
    state.withLock { $0.documents[relay] = document }
  }

  public var fetches: [RelayURL] { state.withLock { $0.fetches } }

  public func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument {
    let document = state.withLock { state in
      state.fetches.append(relay)
      return state.documents[relay]
    }
    guard let document else { throw Unavailable() }
    return document
  }
}

/// Learned limits kept in memory, as a database would keep them between launches.
public actor MemoryLearnedLimits: LearnedLimitsPersistence {
  public private(set) var saved: [RelayURL: PersistedLearnedLimits] = [:]

  public init(_ saved: [RelayURL: PersistedLearnedLimits] = [:]) {
    self.saved = saved
  }

  public func load(relay: RelayURL) -> PersistedLearnedLimits? { saved[relay] }

  public func save(_ limits: PersistedLearnedLimits, relay: RelayURL) {
    saved[relay] = limits
  }
}

/// Learned-limit loads held until the test releases them, so a close can arrive while an open waits.
public final class GatedLearnedLimits: LearnedLimitsPersistence, Sendable {
  private typealias Watcher = (count: Int, continuation: CheckedContinuation<Void, Never>)
  private let state = Mutex<(held: [CheckedContinuation<Void, Never>], watchers: [Watcher])>(([], []))

  public init() {}

  public func load(relay: RelayURL) async -> PersistedLearnedLimits? {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      state.withLock { state in
        state.held.append(continuation)
        let count = state.held.count
        for watcher in state.watchers where watcher.count <= count { watcher.continuation.resume() }
        state.watchers.removeAll { $0.count <= count }
      }
    }
    return nil
  }

  public func save(_ limits: PersistedLearnedLimits, relay: RelayURL) {}

  /// Returns once `count` loads are held (explicit quiescence, no wall-time wait).
  public func waitForLoad(count: Int = 1) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      state.withLock { state in
        if state.held.count >= count {
          continuation.resume()
        } else {
          state.watchers.append((count, continuation))
        }
      }
    }
  }

  /// Releases the load held longest.
  public func releaseFirst() {
    let first = state.withLock { state -> CheckedContinuation<Void, Never>? in
      state.held.isEmpty ? nil : state.held.removeFirst()
    }
    first?.resume()
  }

  public func releaseAll() {
    let held = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      defer { state.held = [] }
      return state.held
    }
    for continuation in held { continuation.resume() }
  }
}

/// Records what reaches the store, per relay, in order.
public actor RecordingStore: PoolEventStore {
  public private(set) var writes: [(relay: RelayURL, ids: [EventID])] = []
  private var known: Set<EventID> = []

  public init() {}

  public func store(_ events: [VerifiedEvent], from relay: RelayURL, for requests: [RequestID]) -> Int {
    writes.append((relay, events.map(\.id)))
    return events.count { known.insert($0.id).inserted }
  }
}

/// A pool on fake I/O: manual clocks and timers, the fake transport and NIP-11 fetcher, recording output, store (or the
/// one given) and learned-limit persistence. Every step ends with `drain()`, so a test sees settled state without waiting on wall
/// time (decision 0002, harness rules).
public struct PoolTestBed: Sendable {
  public let clock: ManualMonotonicClock
  public let wall: ManualWallClock
  public let host: ManualTimerHost
  public let transport = FakeTransport()
  public let output = RecordingOutput()
  public let fetcher: FakeInformationFetcher
  public let store = RecordingStore()
  public let learned: MemoryLearnedLimits
  public let pool: RelayPool

  public init(
    configuration: RelayPoolConfiguration = RelayPoolConfiguration(seed: 1),
    documents: [RelayURL: RelayInformationDocument] = [:], learned: MemoryLearnedLimits = MemoryLearnedLimits(),
    persistence: (any LearnedLimitsPersistence)? = nil, unixMillisecondsAtZero: Int64 = 1_700_000_000_000,
    eventStore: (any PoolEventStore)? = nil, meter: DataUseMeter? = nil, ledger: SharedConnectionLedger? = nil,
    connectionRule: ConnectionLedger.Rule = .held, informationFetcher: (any RelayInformationFetcher)? = nil
  ) {
    clock = ManualMonotonicClock()
    wall = ManualWallClock(following: clock, unixMillisecondsAtZero: unixMillisecondsAtZero)
    host = ManualTimerHost(clock: clock)
    fetcher = FakeInformationFetcher(documents)
    self.learned = learned
    var environment = RelayPoolEnvironment(
      transport: transport, informationFetcher: informationFetcher ?? fetcher, timerHost: host, monotonicClock: clock,
      wallClock: wall, output: output, eventStore: eventStore ?? store, learnedLimits: persistence ?? learned)
    environment.meter = meter
    (environment.ledger, environment.connectionRule) = (ledger, connectionRule)
    pool = RelayPool(configuration: configuration, environment: environment)
  }

  /// Fires the timers due by `instant` (in order, each settled) and drains.
  public func advance(to instant: Instant) async {
    while let next = host.nextFiringDeadline, next <= instant {
      await host.advance(to: next)
      await pool.drain()
    }
    await host.advance(to: instant)
    await pool.drain()
  }

  public func advance(by interval: Interval) async {
    await advance(to: clock.now + interval)
  }

  /// Plays the relay on the latest connection: delivers one frame and drains.
  public func relay(_ text: String) async {
    await transport.latest?.deliver(text: text)
    await pool.drain()
  }

  public func relay(_ event: TransportEvent) async {
    await transport.latest?.deliver(event)
    await pool.drain()
  }

  public var events: [PoolEvent] {
    get async { await output.events }
  }
}
