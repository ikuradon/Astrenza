import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A search on relays through the shell (docs/spec.md, "Search and hashtags").
@Suite(.serialized, .hangCap)
struct SyncShellSearchTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  /// What the relay found comes in its order before the end, a post stored long ago included; only the relay named is
  /// asked, and the relay's coverage stays as it was.
  @Test func theFindsComeInTheRelaysOrder() async throws {
    let bed = try await World.discovered()
    let finds = [30, 10, 20].map { second in
      Fix.authors[2].sign(createdAt: Fix.now - second, kind: 1, content: "found word \(second)")
    }
    let other = Fix.authors[2].sign(createdAt: Fix.now - 5, kind: 1, content: "something else")
    // Past the end its author gave it (NIP-40): no find.
    let ended = Fix.authors[2].sign(
      createdAt: Fix.now - 15, kind: 1, tags: [["expiration", "\(Fix.now)"]], content: "found word that ended")
    bed.network.add(Fix.relay(Fix.relayC, []))
    bed.network.store(finds + [other, ended], on: Fix.relayC)
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: finds[1]))], from: Fix.relayA)

    var spec = QuerySpec(authors: [], kinds: [1], since: 7, recordsCoverage: false)
    spec.search = "word"
    spec.relays = [Fix.relayC]
    let reader = await World.read(spec, in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(reader.updates.first == .local([]), "no stored event matches a search")
    #expect(
      reader.updates.dropFirst() == [.answered(RelayAnswers(answered: [Fix.relayC])), .found(finds), .ended(.complete)])
    #expect(World.queryRequests(bed, since: 7) == [Fix.relayC])
    #expect(try finds.allSatisfy { try bed.store.event(id: $0.id) != nil })
    let covered = try ShapeCoverage.load(from: bed.store, account: Fix.account.publicKey, relays: [Fix.relayC])
    #expect(covered.ranges.isEmpty)
  }

  /// A relay's NIP-11 document says whether it searches.
  @Test func aRelaySaysWhetherItSearches() async throws {
    let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 1)])
    bed.fetcher.set(RelayInformationDocument(supportedNIPs: [1, 11, 50]), for: Fix.relayA)
    bed.fetcher.set(RelayInformationDocument(supportedNIPs: [1, 11]), for: Fix.own)
    await bed.discoverAndStart()
    let relays = await bed.state.relays
    #expect(relays[Fix.relayA]?.searches == true)
    #expect(relays[Fix.own]?.searches == false)
  }
}
