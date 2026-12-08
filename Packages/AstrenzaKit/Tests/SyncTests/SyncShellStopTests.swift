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
      for _ in 0..<500 where resolver.asked < 4 {
        await deliver()
        try await Task.sleep(for: .milliseconds(5))
      }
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
    // The cancelled lookups end; none starts in their place.
    for _ in 0..<100 where await !sync.tasks.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await sync.tasks.isEmpty)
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
}

/// A NIP-05 resolver whose lookups hang until cancelled; it counts the lookups asked.
final class SlowNIP05Resolver: NIP05Resolving {
  private let count = Mutex(0)

  var asked: Int { count.withLock { $0 } }

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    count.withLock { $0 += 1 }
    try? await Task.sleep(for: .seconds(30))
    throw .nameNotFound
  }
}
