import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// `Sync.stop()`, stale timer wake-ups and the shell's sessions over a close and a reopen (decision 0002, M2b-5b shell
/// rules).
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellStopTests {
  typealias Fix = SyncFixtures

  /// Discovery waiting for NIP-05 lookups that hang until cancelled, on fake relays and manual time.
  struct HangingLookups {
    let network = RelayNetwork()
    let transport = FakeTransport()
    let resolver = SlowNIP05Resolver()
    let sync: Sync

    init() throws {
      let followed = (0..<12).map { TestSigner(label: "shell-named-\($0)") }
      let profiles = followed.enumerated().map { index, signer in
        signer.sign(createdAt: Fix.now - 100, kind: 0, content: #"{"nip05":"n\#(index)@names.example.com"}"#)
      }
      let clock = ManualMonotonicClock()
      network.add(Fix.relay(Fix.bootA, Fix.accountEvents(follows: followed) + profiles))
      network.add(Fix.relay(Fix.bootB))
      let environment = SyncEnvironment(
        transport: transport, informationFetcher: FakeInformationFetcher(), timerHost: ManualTimerHost(clock: clock),
        monotonicClock: clock, wallClock: ManualWallClock(following: clock, unixMillisecondsAtZero: Fix.now * 1000),
        store: try GRDBStore(), nip05: resolver)
      sync = Sync(account: Fix.account.publicKey, settings: Fix.settings, environment: environment)
    }

    func deliver() async {
      let deliveries = network.handleNewActions(transport.actions)
      let sockets = transport.connections
      for case .event(let socket, let event) in deliveries { await sockets[socket].deliver(event) }
    }

    /// Discovery reaches its NIP-05 step: lookups run (at most four at once) and hang.
    func discoverUntilLookupsRun() async throws {
      await sync.discover()
      try #require(
        await spin(until: {
          await deliver()
          return resolver.asked >= 4
        }))
    }
  }

  /// A wake-up of a timer that was moved or cancelled meanwhile is dropped by the shell (here: discovery's NIP-05
  /// deadline, which would end the step early).
  @Test func aStaleTimerWakeUpIsDropped() async throws {
    let world = try HangingLookups()
    try await world.discoverUntilLookupsRun()
    #expect(await world.sync.discovery?.phase == .nip05)
    let current = try #require(await world.sync.timers.pendingKeys.first)
    await world.sync.enqueue(.timer(current, TimerToken(.max)))
    #expect(await world.sync.discovery?.phase == .nip05, "the stale wake-up did not end the NIP-05 step")
    #expect(await world.sync.timers.pendingKeys == [current])
    await world.sync.stop()
  }

  /// Stop ends the work: no NIP-05 lookup starts after it (the queued ones are dropped), no session stays open or
  /// opens, and no input is handled, also from the relays' late answers.
  @Test func stopEndsTheLookupsTheSessionsAndTheInputs() async throws {
    let world = try HangingLookups()
    let sync = world.sync
    let resolver = world.resolver
    try await world.discoverUntilLookupsRun()
    let asked = resolver.asked
    #expect(asked == 4)
    await sync.stop()
    let performed = await sync.performed
    // The cancelled lookups end (a lookup that was not cancelled never ends); none starts in their place.
    guard await spin(until: { await sync.tasks.isEmpty }) else { return }
    #expect(resolver.asked == asked, "no lookup starts after stop")
    #expect(await sync.nip05Queue.isEmpty)
    await sync.discover()
    await sync.startHome()
    await sync.resume()
    await world.deliver()
    await sync.drain()
    #expect(await sync.performed == performed, "no input is handled after stop")
    #expect(await sync.inbox.isEmpty)
    #expect(await sync.pool.sessionKeys.isEmpty)
    #expect(await sync.timers.pendingKeys.isEmpty)
  }

  /// Discovery closed the bootstrap relays' sessions and the home plan reopened them. The pool's report of the first
  /// close comes later through its pipeline: the shell keeps the reopened session, and `stop()` closes it.
  @Test func aLateCloseReportDoesNotForgetTheReopenedSession() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays.contains(Fix.bootA) == true)
    #expect(await bed.sync.pool.sessionKeys.map(\.relay).contains(Fix.bootA))
    let key = SessionKey(relay: Fix.bootA, account: Fix.account.publicKey)
    await bed.sync.enqueue(.pool([.sessionClosed(key)]))
    #expect(await bed.sync.sessions[Fix.bootA] == .outbox)
    await bed.sync.stop()
    #expect(await bed.sync.pool.sessionKeys.isEmpty)
  }

  /// `stop()` comes while a session open is in flight (the pool awaits the relay's persisted limits): the open that
  /// completes after it is closed again, and no session stays.
  @Test func stopDuringASessionOpenLeavesNoSession() async throws {
    let clock = ManualMonotonicClock()
    let network = RelayNetwork()
    let discovery = Fix.accountEvents(follows: [Fix.authors[0]]) + [Fix.relayList(Fix.authors[0], write: [Fix.relayA])]
    for relay in [Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own), Fix.relay(Fix.relayA)] {
      network.add(relay)
    }
    let transport = FakeTransport()
    let gate = GatedLimits()
    let environment = SyncEnvironment(
      transport: transport, informationFetcher: FakeInformationFetcher(), timerHost: ManualTimerHost(clock: clock),
      monotonicClock: clock, wallClock: ManualWallClock(following: clock, unixMillisecondsAtZero: Fix.now * 1000),
      store: try GRDBStore(), nip05: FakeNIP05Resolver(), learnedLimits: gate)
    let sync = Sync(account: Fix.account.publicKey, settings: Fix.settings, environment: environment)
    await sync.discover()
    for _ in 0..<100 {
      await sync.drain()
      let deliveries = network.handleNewActions(transport.actions)
      if deliveries.isEmpty { break }
      let sockets = transport.connections
      for case .event(let socket, let event) in deliveries { await sockets[socket].deliver(event) }
    }
    #expect(await sync.discoveryResult != nil)
    await gate.arm()
    let starting = Task { await sync.startHome() }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    await sync.stop()
    await gate.release()
    await starting.value
    await sync.pool.drain()
    #expect(await sync.pool.sessionKeys.isEmpty)
    #expect(await sync.sessions.isEmpty)
  }

  @Test func stopDuringTheSessionCheckLeavesNoSession() async throws {
    let bed = try SyncWorld.twoRelays(budget: 5)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.discoveryResult != nil)
    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    let opened = bed.transport.actions.count
    let starting = Task { await bed.sync.startHome() }
    guard await spin(until: { await gate.holding > 0 }) else { return }
    await bed.sync.stop()
    await gate.release()
    await starting.value
    await bed.sync.pool.drain()
    #expect(await bed.sync.pool.sessionKeys.isEmpty)
    #expect(await bed.sync.sessions.isEmpty)
    // The session opened during `startHome()` was closed again.
    let actions = bed.transport.actions.dropFirst(opened)
    let sockets = actions.compactMap { if case .open(let socket, _) = $0 { socket } else { nil } }
    #expect(!sockets.isEmpty)
    for socket in sockets {
      #expect(actions.contains { if case .close(socket, _) = $0 { true } else { false } })
    }
  }
}

/// Holds whoever passes it until released; later passes go through.
actor Gate {
  private var open = false
  private var held: [CheckedContinuation<Void, Never>] = []

  var holding: Int { held.count }

  func pass() async {
    if !open { await withCheckedContinuation { held.append($0) } }
  }

  func release() {
    open = true
    for continuation in held { continuation.resume() }
    held = []
  }
}

/// A NIP-05 resolver whose lookups hang until cancelled; it counts the lookups asked.
final class SlowNIP05Resolver: NIP05Resolving {
  private let count = Mutex(0)

  var asked: Int { count.withLock { $0 } }

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    count.withLock { $0 += 1 }
    // A stream that never yields or finishes: iterating it ends only when the task is cancelled. A long sleep would
    // also end on its own, and a lookup the shell failed to cancel would then look cancelled.
    let (never, keep) = AsyncStream.makeStream(of: Never.self)
    for await _ in never {}
    withExtendedLifetime(keep) {}
    throw .nameNotFound
  }
}

/// Learned limits whose `load` is held while armed, so a test can call `stop()` while a session open is in flight.
actor GatedLimits: LearnedLimitsPersistence {
  private var armed = false
  private var held: [CheckedContinuation<Void, Never>] = []

  var holding: Int { held.count }

  func arm() { armed = true }

  func release() {
    armed = false
    for continuation in held { continuation.resume() }
    held = []
  }

  func load(relay: RelayURL) async -> PersistedLearnedLimits? {
    if armed { await withCheckedContinuation { held.append($0) } }
    return nil
  }

  func save(_ limits: PersistedLearnedLimits, relay: RelayURL) async {}
}
