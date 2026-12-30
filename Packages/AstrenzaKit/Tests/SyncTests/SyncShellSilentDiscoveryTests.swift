import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Store
import SyncCore
import Testing

@testable import Sync

/// A discovery that relays did not answer: it says nothing of what the account has, so it is neither kept nor offered as
/// an account without anything, and it is made again as soon as there is a reason to.
@Suite(.serialized, .hangCap)
struct SyncShellSilentDiscoveryTests {
  typealias Fix = SyncFixtures
  typealias Launch = SyncShellLaunchTests

  static func reach(_ relays: [RelayURL], _ reachable: Bool, in bed: SyncTestBed) {
    for relay in relays { bed.network.setReachable(relay, reachable) }
  }

  static func isSaved(_ bed: SyncTestBed) throws -> Bool {
    try bed.store.discoverySnapshot(account: Fix.account.publicKey, bootstrap: Fix.settings.bootstrap) != nil
  }

  /// A pull, and time for everybody it asks: with no relay open yet its resume may end before it is seen to run.
  static func pull(_ bed: SyncTestBed) async {
    let handled = await bed.sync.calls(.home).resumesHandled
    let refresh = Task { await bed.sync.refresh() }
    _ = await spin(until: { await bed.sync.calls(.home).resumesHandled > handled })
    await bed.advance(by: .seconds(60))
    _ = await refresh.value
  }

  /// The entry screen: it says so, and looks the same account up again.
  @Test func aFirstDiscoveryNoRelayAnsweredIsNotKept() async throws {
    let bed = try SyncWorld.make()
    Self.reach([Fix.bootA, Fix.bootB], false, in: bed)
    await bed.sync.discover()
    await bed.advance(by: .seconds(60))
    let silent = await bed.state.discovery
    #expect(silent.phase == .finished && silent.isUnanswered && silent.account?.followCount == 0)
    #expect(try !Self.isSaved(bed), "nothing was found out")

    Self.reach([Fix.bootA, Fix.bootB], true, in: bed)
    await bed.sync.discover()
    await bed.advance(by: .seconds(60))
    let found = await bed.state.discovery
    #expect(found.phase == .finished && !found.isUnanswered && found.account?.followCount == 4)
    #expect(try Self.isSaved(bed))
  }

  /// An account of this device whose result is gone opens its Home all the same. The follows come with the next pull, not
  /// after 15 minutes, or when the network is back.
  @Test(arguments: [false, true])
  func anAccountOfThisDeviceOpensAndIsLookedUpAgain(byPull: Bool) async throws {
    let bed = try SyncWorld.make()
    Self.reach([Fix.bootA, Fix.bootB], false, in: bed)
    await bed.sync.launch()
    await bed.advance(by: .seconds(60))
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.homeRuns)
    #expect(await bed.sync.homeAuthors() == [Fix.account.publicKey])

    if !byPull { await bed.sync.setNetworkPath(NetworkPathStatus(available: false)) }
    Self.reach([Fix.bootA, Fix.bootB], true, in: bed)
    if byPull {
      await Self.pull(bed)
    } else {
      await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    }
    await bed.advance(by: .seconds(60))
    #expect(await bed.sync.homeAuthors()?.count == 5)
    #expect(await !bed.state.discovery.isUnanswered)
  }

  /// A version before kept such an empty result, and Home stands on it: a launch without an answer does not renew it.
  @Test func anEmptyResultThatWasKeptIsReplacedAtTheNextPull() async throws {
    let store = try GRDBStore()
    let empty = DiscoverySnapshot(result: DiscoveryResult(account: Fix.account.publicKey), finishedAt: 1)
    try store.save(empty, account: Fix.account.publicKey)
    let bed = try SyncWorld.make(store: store)
    Self.reach([Fix.bootA, Fix.bootB], false, in: bed)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.advance(by: .seconds(60))
    #expect(try Launch.snapshot(store).finishedAt == 1)

    Self.reach([Fix.bootA, Fix.bootB], true, in: bed)
    await Self.pull(bed)
    #expect(await bed.sync.homeAuthors()?.count == 5)
    #expect(try Launch.snapshot(store).result.follows.count == 4)
  }

  /// One relay answers that it has nothing, and the one that has the lists is silent: the account can be opened, and the
  /// next pull asks again. When every relay answered, it has nothing, and is left in peace.
  @Test(arguments: [false, true])
  func anAccountWithoutAFollowListIsAskedForAgainOnlyWhereARelayWasSilent(isSilent: Bool) async throws {
    let relays = [Fix.bootA, Fix.bootB, Fix.own].map { Fix.relay($0) }
    let bed = try SyncTestBed(account: Fix.account.publicKey, relays: relays)
    if isSilent { Self.reach([Fix.bootA], false, in: bed) }
    await bed.sync.discover()
    await bed.advance(by: .seconds(60))
    #expect(await !bed.state.discovery.isUnanswered)
    #expect(try Self.isSaved(bed))
    await bed.sync.startHome()
    await bed.settle()
    let before = Launch.discoveryRequests(bed)
    await Self.pull(bed)
    #expect((Launch.discoveryRequests(bed) > before) == isSilent)
  }

  /// Without a network nobody is asked, and the screen that waits can say so; it goes on by itself.
  @Test func aDiscoveryWithoutANetworkSaysWhatItWaitsFor() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false))
    await bed.sync.discover()
    await bed.advance(by: .seconds(120))
    let waiting = await bed.state
    #expect(waiting.discovery.phase == .running(.account) && waiting.paused == .networkPathDown)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.settle()
    #expect(await bed.state.paused == nil)
    #expect(await bed.state.discovery.account?.followCount == 4)
  }
}
