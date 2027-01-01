import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A set of emoji that is not where its maker writes (docs/spec.md, "Post detail"): the second question for it goes to
/// the relays the account reads.
@Suite(.serialized, .hangCap)
struct SyncShellSecondLookTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  /// By author 1, who writes to relay C.
  static let set = Fix.authors[1].sign(
    createdAt: Fix.now - 100, kind: 30_030, tags: [["d", "cats"], ["emoji", "cat", "https://example.com/cat.png"]],
    content: "")

  static func question(second: Bool) -> QuerySpec {
    var spec = QuerySpec(
      authors: [set.pubkey], kinds: [30_030], tags: ["d": ["cats"]], pages: 1, recordsCoverage: false)
    spec.asksOwnRelays = second
    return spec
  }

  @Test func aSetOnlyAReadRelayHasIsFoundThere() async throws {
    let bed = try await World.besideHome(socketCap: 8)
    bed.network.store([Self.set], on: Fix.own)
    #expect(await World.ended(await World.read(Self.question(second: false), in: bed), in: bed) == .complete)
    #expect(try bed.store.event(id: Self.set.id) == nil, "the maker's relay has it after all")
    let second = await World.read(Self.question(second: true), in: bed)
    await World.ended(second, in: bed)
    let answers = second.updates.compactMap { if case .answered(let answers) = $0 { answers.answered } else { nil } }
    #expect(answers.last == [Fix.own], "it is not told who answered")
    #expect(try bed.store.event(id: Self.set.id) == Self.set)
  }

  /// With "My relays only" the first question was there already, and the second one asks nobody.
  @Test func withOnlyTheOwnRelaysNobodyElseIsAsked() async throws {
    typealias OwnRelays = SyncShellOwnRelaysTests
    let bed = try OwnRelays.world()
    try OwnRelays.keep([Fix.relayList(Fix.authors[1], write: [Fix.relayC])], in: bed)
    bed.network.store([Self.set], on: Fix.relayC)
    await OwnRelays.start(bed)
    #expect(await OwnRelays.end(Self.question(second: false), in: bed) == .complete)
    let asked = OwnRelays.requests(bed)
    #expect(await OwnRelays.end(Self.question(second: true), in: bed) == .partial([.noRelay]))
    #expect(OwnRelays.requests(bed) == asked && Set(asked.keys) == OwnRelays.readRelays)
    #expect(OwnRelays.opened(bed) == OwnRelays.readRelays)
    #expect(try bed.store.event(id: Self.set.id) == nil)
  }
}
