import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A follow list is replaced as a whole, so one written from an old list takes every follow made since with it (spec,
/// "Writing").
@Suite(.serialized, .hangCap)
struct SyncShellFollowListTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  static func list(at time: Int64, _ people: [TestSigner]) -> Event {
    Fix.account.sign(createdAt: time, kind: 3, tags: people.map { ["p", $0.publicKey.hex] }, content: "")
  }

  static let old = list(at: Fix.now - 1000, [Fix.authors[1]])
  static let newer = list(at: Fix.now - 10, [Fix.authors[1], Fix.authors[2]])

  /// The answer, with the relays' answers delivered and the time gone that a silent one takes.
  static func answer(_ bed: SyncTestBed) async -> FollowListAnswer {
    let answer = Task { await bed.sync.followList() }
    while await bed.sync.queryStreams.lastStream == 0 { await Task.yield() }
    await bed.settle()
    await bed.advance(by: .seconds(15))
    return await answer.value
  }

  /// Another app changed the list after this device read it.
  @Test func theNewestListIsAskedFromTheRelays() async throws {
    let bed = try Outbox.world()
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    bed.network.store([Self.newer], on: Fix.relayA)
    #expect(await Self.answer(bed) == .newest(Self.newer))
  }

  /// No relay answers: what this device holds may be old, and nothing may be written from it.
  @Test func aListNobodyConfirmedIsUnknown() async throws {
    let bed = try Outbox.world(own: { $0.neverAnswer = true }, relayA: { $0.neverAnswer = true })
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: Self.old))], from: nil)
    #expect(await Self.answer(bed) == .unknown)
  }

  /// "None" would write a list of one person over a list that only was not found.
  @Test func noListIsBelievedOnlyWhenEveryRelayAnswered() async throws {
    for silent in [false, true] {
      let bed = try Outbox.world(relayA: { $0.neverAnswer = silent })
      await bed.discoverAndStart()
      #expect(await Self.answer(bed) == (silent ? .unknown : .none), "relay A silent: \(silent)")
    }
  }

  /// The new list goes to the account's relays and to the index relays, where a new device looks for it, not to the
  /// people it names; Home reads the new person from then on.
  @Test func aNewListReachesTheIndexRelaysAndHome() async throws {
    let bed = try Outbox.world()
    for relay in [Fix.own, Fix.bootA] { bed.network.store([Self.old], on: relay) }
    await bed.discoverAndStart()
    #expect(await bed.sync.discoveryResult?.follows == [Fix.authors[1].publicKey])
    try await bed.sync.publish(Self.newer)
    await bed.settle()
    await bed.advance(by: .seconds(60))
    for relay in [Fix.own, Fix.relayA, Outbox.index] { #expect(Outbox.holds(relay, Self.newer, in: bed), "\(relay)") }
    #expect(!Outbox.holds(Fix.relayC, Self.newer, in: bed), "sent to a followed person's relay")
    #expect(await bed.sync.discoveryResult?.follows == RelayLists.follows(contactList: Self.newer))
  }
}
