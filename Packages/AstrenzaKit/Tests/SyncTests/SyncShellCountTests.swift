import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import Sync

/// How much relays say they have (NIP-45; docs/spec.md, "Post detail").
@Suite(.serialized, .hangCap)
struct SyncShellCountTests {
  typealias Fix = SyncFixtures

  private static let post = Fix.notes(Fix.authors[0], count: 1)[0]
  private static let reactions = Filter(kinds: [7], tagValues: ["e": [post.id.hex]])

  /// Home reads two relays: both say that they count.
  private static func world() async throws -> SyncTestBed {
    let bed = try SyncWorld.make(notes: [0: [post]])
    for relay in [Fix.relayA, Fix.own] {
      bed.fetcher.set(RelayInformationDocument(supportedNIPs: [1, 45]), for: relay)
    }
    await bed.discoverAndStart()
    for (relay, count) in [(Fix.own, 2), (Fix.relayA, 3)] {
      bed.network.store(
        (0..<count).map {
          Fix.authors[$0].sign(createdAt: Fix.now, kind: 7, tags: [["e", post.id.hex]], content: "+")
        },
        on: relay)
    }
    return bed
  }

  private static func ask(_ bed: SyncTestBed, _ relays: [RelayURL], open: Int) async -> Task<Int?, Never> {
    let asked = Task { await bed.sync.count(reactions, on: relays) }
    _ = await spin(until: { await bed.sync.queryStreams.counts.open.count == open })
    return asked
  }

  /// The relay with the most counts. One that never said that it does is not asked, and a strange one not connected to.
  @Test func theRelayWithTheMostSaysTheNumber() async throws {
    let bed = try await Self.world()
    #expect(await bed.state.relays[Fix.relayA]?.counts == true)
    let asked = await Self.ask(bed, [Fix.own, Fix.relayC, Fix.relayA], open: 2)
    await bed.settle()
    #expect(await asked.value == 3)
    let stranger = RelayURL("wss://relay-d.example.com")
    #expect(await bed.sync.count(Self.reactions, on: [Fix.relayC, stranger]) == nil)
    #expect(await bed.sync.sessions[stranger] == nil)
  }

  /// A relay that says nothing holds nobody up, and neither does the end of the sync.
  @Test func aSilentRelayIsGivenUp() async throws {
    let bed = try await Self.world()
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    let asked = await Self.ask(bed, [Fix.relayA], open: 1)
    await bed.settle()
    await bed.advance(by: RelayCounts.deadline)
    #expect(await asked.value == nil)
    let left = await Self.ask(bed, [Fix.relayA], open: 1)
    await bed.sync.stop()
    #expect(await left.value == nil)
  }
}
