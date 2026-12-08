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
}
