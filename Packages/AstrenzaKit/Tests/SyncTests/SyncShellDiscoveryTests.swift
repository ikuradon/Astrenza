import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import Synchronization
import Testing

@testable import Store
@testable import Sync
@testable import SyncCore

/// Discovery refreshes through the shell (decision 0002, cheap refetch): the stored lists are the known versions, and a
/// fetch that ends without an answer leaves its authors to the next step.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellDiscoveryTests {
  typealias Fix = SyncFixtures

  /// The REQ filters sent since the action at `from`.
  static func sentFilters(_ bed: SyncTestBed, from: Int = 0) -> [Filter] {
    bed.transport.actions.dropFirst(from).flatMap { action -> [Filter] in
      guard case .send(_, let text) = action, let message = try? ClientMessage(json: Array(text.utf8)),
        case .req(_, let filters) = message
      else { return [] }
      return filters
    }
  }

  @Test func aSecondDiscoveryAsksOnlyForNewerLists() async throws {
    let bed = try SyncWorld.make()
    await bed.sync.discover()
    await bed.settle()
    #expect(Self.sentFilters(bed).allSatisfy { $0.since == nil }, "nothing known yet")
    let before = bed.transport.actions.count
    await bed.sync.discover()
    await bed.settle()
    let filters = Self.sentFilters(bed, from: before)
    let account = Fix.account.publicKey
    // The account's three lists were stored at now - 5000.
    let accountFilters = filters.filter { $0.authors == [account] }
    #expect(!accountFilters.isEmpty)
    #expect(accountFilters.allSatisfy { $0.since == Fix.now - 5000 + 1 }, "\(accountFilters)")
    // Author 0's kind 10002 was stored at now - 4000: it is asked for with since, as unchanged it keeps its route.
    let relayLists = filters.filter { $0.kinds == [10_002] && $0.authors?.contains(Fix.authors[0].publicKey) == true }
    #expect(!relayLists.isEmpty && relayLists.allSatisfy { $0.since == Fix.now - 4000 + 1 }, "\(relayLists)")
    let result = try #require(await bed.sync.discoveryResult)
    #expect(result.follows.count == 4)
    #expect(result.routes[Fix.authors[0].publicKey]?.relays == [Fix.relayA])
    #expect(await bed.state.discovery.account?.name == "shell", "the stored profile is used")
  }

  /// The first index relay is down on the second discovery. Its fetch for author 0's relay list ends without an answer,
  /// so the next step asks for it (still from the stored version on), finds a newer list there and routes by it.
  @Test func aFetchWithoutAnAnswerLeavesItsAuthorsToTheNextStep() async throws {
    let index = RelayURL("wss://purplepag.es")
    let author = Fix.authors[0]
    let older = Fix.relayList(author, write: [Fix.relayA])
    let newer = author.sign(
      createdAt: Fix.now - 1000, kind: 10_002, tags: [["r", Fix.relayB.string, "write"]], content: "")
    var settings = Fix.settings
    settings.bootstrapRelays = [index.string, Fix.bootA.string]
    let relays = [
      Fix.relay(index, [older]), Fix.relay(Fix.bootA, Fix.accountEvents(follows: [author]) + [older]),
      Fix.relay(Fix.own), Fix.relay(Fix.relayA), Fix.relay(Fix.relayB),
    ]
    let bed = try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.discoveryResult?.routes[author.publicKey]?.relays == [Fix.relayA])
    // Before the second discovery: the index relay goes down, and a newer list reaches the other bootstrap relay.
    bed.network.setReachable(index, false)
    await bed.deliver(bed.network.publish(newer, on: Fix.bootA))
    let before = bed.transport.actions.count
    await bed.sync.discover()
    await bed.settle()
    // The fetch on the unreachable relay ends without an answer once the pool gives up on it.
    await bed.advance(by: .seconds(60))
    #expect(await bed.state.discovery.phase == .finished)
    let asked = Self.sentFilters(bed, from: before).filter { $0.kinds == [10_002] && $0.authors == [author.publicKey] }
    #expect(asked.allSatisfy { $0.since == older.createdAt + 1 }, "\(asked)")
    let result = try #require(await bed.sync.discoveryResult)
    #expect(result.routes[author.publicKey]?.relays == [Fix.relayB], "the newer list from the next step")
  }
}
