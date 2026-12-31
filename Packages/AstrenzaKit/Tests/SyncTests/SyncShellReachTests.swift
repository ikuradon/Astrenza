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

/// How many relays the shell reads (docs/spec.md, "Relays and data"): Home and the timeline in its place together, and
/// fewer in Low Data Mode.
@Suite(.serialized, .hangCap)
struct SyncShellReachTests {
  typealias Fix = SyncFixtures

  static func relay(_ index: Int) -> RelayURL { RelayURL("wss://\(index).reach.example.com") }

  /// Whom each account follows: twenty people for the account, thirty others for each of two people, everybody with two
  /// relays of their own.
  static func world(
    settings: SyncSettings = Fix.settings, savesPower: @escaping @Sendable () -> Bool = { false }
  ) throws -> SyncTestBed {
    let people = (0..<80).map { TestSigner(label: "reach-shell-\($0)") }
    let follows = { (list: ArraySlice<TestSigner>) -> [NostrKit.Tag] in list.map { ["p", $0.publicKey.hex] } }
    var events = [
      Fix.account.sign(createdAt: Fix.now - 5000, kind: 3, tags: follows(people[..<20]), content: ""),
      Fix.account.sign(createdAt: Fix.now - 5000, kind: 10_002, tags: [["r", Fix.own.string]], content: ""),
      Fix.authors[0].sign(createdAt: Fix.now - 5000, kind: 3, tags: follows(people[20..<50]), content: ""),
      Fix.authors[1].sign(createdAt: Fix.now - 5000, kind: 3, tags: follows(people[50...]), content: ""),
    ]
    events += people.enumerated().map { Fix.relayList($1, write: [relay(2 * $0), relay(2 * $0 + 1)]) }
    let relays = [Fix.bootA, Fix.bootB, Fix.own].map { Fix.relay($0, $0 == Fix.bootA ? events : []) }
    return try SyncTestBed(
      account: Fix.account.publicKey, settings: settings, relays: relays + (0..<160).map { Fix.relay(relay($0)) },
      savesPower: savesPower, adjust: { _ in })
  }

  @Test func homeAndTwoTimelinesStayUnderSixtyTogether() async throws {
    let bed = try Self.world()
    await bed.discoverAndStart()
    let home = try #require(await bed.state.plan)
    #expect(home.relays.count == 41 && home.unrouted.isEmpty, "the own relay, and two for each of twenty people")
    for person in Fix.authors[..<2] {
      _ = await bed.open(.home(of: person.publicKey))
      await bed.advance(by: .seconds(11))
      let side = try #require(await bed.side.plan)
      #expect(Set(home.relays).union(side.relays).count == 60, "the rest of the sixty")
      #expect(await bed.state.plan == home)
      #expect(await bed.sync.sessions.count <= 72)
    }
  }

  /// Low Data Mode has the smaller numbers of the relays, at once at the start; and they come back when it ended a while
  /// ago.
  @Test func lowDataModeReadsFewerRelays() async throws {
    let bed = try Self.world()
    await bed.sync.setMobileData(true, picturesWait: true, settles: true)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, isConstrained: true, isExpensive: true))
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays.count == 8)
    await bed.sync.setMobileData(true, picturesWait: true, settles: true)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, isExpensive: true))
    await bed.advance(by: .seconds(59))
    #expect(await bed.state.plan?.relays.count == 8)
    await bed.advance(by: .seconds(1))
    #expect(await bed.state.plan?.relays.count == 41, "mobile data alone changes nothing")
  }

  /// Low Power Mode has the same smaller numbers at once, at the start and while the app runs, also when it changed while
  /// the app was away. Nothing of it is a setting: with it goes what it did.
  @Test func lowPowerModeReadsFewerRelaysAsLongAsItIsOn() async throws {
    let isSaving = Mutex(true)
    let bed = try Self.world(savesPower: { isSaving.withLock { $0 } })
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays.count == 20)
    isSaving.withLock { $0 = false }
    await bed.sync.powerModeChanged()
    await bed.settle()
    #expect(await bed.state.plan?.relays.count == 41)
    await bed.sync.setForeground(false)
    isSaving.withLock { $0 = true }
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(await bed.state.plan?.relays.count == 20)
    #expect(await bed.sync.settings == Fix.settings)
  }

  /// A relay that did not open today and yesterday is kept as gone for the next start, with the days it was tried on.
  @Test func aRelayThatIsGoneIsKeptForTheNextStart() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3)
    let failure = GoneRelays.Failure(
      since: Fix.now - 9 * 86_400, tried: Fix.now - 60, days: 5, counted: Fix.now - 7200)
    let gone = GoneRelays(failures: [Fix.relayA: failure])
    await bed.sync.save(gone)
    #expect(await bed.sync.storedGoneRelays() == gone && gone.relays == [Fix.relayA])
    await bed.discoverAndStart()
    #expect(await bed.state.plan?.relays == [Fix.own, Fix.relayB])
    #expect(bed.sockets(to: Fix.relayA) == 0)
  }
}
