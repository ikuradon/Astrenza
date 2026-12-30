import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Store
@testable import Sync

/// A launch shows Home's posts first (docs/spec.md, "Home"): the discovery behind them waits until they show, always
/// runs then, and what Home needs of the store before is read in few reads.
@Suite(.serialized, .hangCap)
struct SyncShellHomeFirstTests {
  typealias Fix = SyncFixtures
  typealias Launch = SyncShellLaunchTests

  enum Opening: CaseIterable {
    case inFront
    case behindTheHomeScreen
    case offline
  }

  /// Who was followed with another app arrives at the next launch, wherever Home opened.
  @Test(arguments: Opening.allCases)
  func followsMadeElsewhereArriveOnceHomeOpened(_ opening: Opening) async throws {
    let (store, _) = try await Launch.firstRun()
    let kept = Array(Fix.authors.prefix(3))
    let newer = Fix.account.sign(
      createdAt: Fix.now - 100, kind: 3, tags: kept.map { ["p", $0.publicKey.hex] }, content: "")
    let bed = try SyncWorld.make(store: store)
    bed.network.store([newer], on: Fix.bootA)
    await bed.sync.launch()
    await bed.sync.startHome(discoversLater: true)
    await bed.settle()
    #expect(await bed.state.plan != nil, "the home sync did not start")
    #expect(Launch.discoveryRequests(bed) == 0, "discovery did not wait for Home")

    switch opening {
    case .inFront: await bed.sync.homeOpened()
    case .behindTheHomeScreen:
      await bed.sync.setForeground(false)
      await bed.sync.homeOpened()
      await bed.settle()
      #expect(Launch.discoveryRequests(bed) == 0)
      await bed.sync.setForeground(true)
    case .offline:
      await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
      await bed.sync.homeOpened()
      await bed.settle()
      #expect(Launch.discoveryRequests(bed) == 0)
      await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    }
    await bed.settle()
    #expect(await bed.state.discovery.followsChanges == 1)
    #expect((await bed.sync.machine?.follows).map { Set($0) } == Set(kept.map(\.publicKey)))
    #expect(await bed.sync.lastDiscoveryFinish != nil)
  }

  /// Author 0 withdrew their relay list. Discovery was not given their stored follow list, which names relay C, because
  /// the relay list was enough: it fetches the follow list whole, and author 0 is read from relay C.
  @Test func aFollowListIsReadOnceItIsNeeded() async throws {
    let author = Fix.authors[0]
    let followList = author.sign(
      createdAt: Fix.now - 4000, kind: 3, tags: [["p", Fix.account.publicKey.hex]],
      content: #"{"\#(Fix.relayC.string)":{"read":true,"write":true}}"#)
    let (store, _) = try await Launch.firstRun()
    _ = try store.ingest([followList], from: Fix.bootA)
    let bed = try SyncWorld.make(store: store)
    await bed.sync.launch()
    let known = await bed.sync.knownLists()
    #expect(!known.contains { $0.id == followList.id }, "the follow list of somebody with a relay list was decoded")
    #expect(known.contains { $0.kind == 3 && $0.pubkey == Fix.authors[1].publicKey }, "no relay list, not known")

    let withdrawn = author.sign(createdAt: Fix.now - 100, kind: 10_002, content: "")
    bed.network.store([followList, withdrawn], on: Fix.bootA)
    await bed.sync.startHome()
    await bed.settle()
    let route = await bed.sync.discoveryResult?.routes[author.publicKey]
    #expect(route == AuthorRoute(author: author.publicKey, relays: [Fix.relayC], source: .contactList))
  }

  /// The one read of the coverage finds what reading it shape by shape does, for the relays asked and this account only:
  /// Home's gap markers come from it.
  @Test func theCoverageOfAllRelaysIsReadAtOnce() throws {
    let store = try GRDBStore()
    let (account, other) = (Fix.account.publicKey, Fix.authors[3].publicKey)
    let (one, two) = (Fix.authors[0].publicKey, Fix.authors[1].publicKey)
    let kinds = SyncConfig().kinds
    func record(_ filter: Filter, _ range: ClosedRange<Int64>, on relay: RelayURL, by reader: PublicKey) throws {
      try store.recordFilterShape(filter.shape, relay: relay, account: reader)
      try store.recordCompleted(
        CoverageInterval(relay: relay, shape: filter.shape, since: range.lowerBound, until: range.upperBound),
        account: reader)
    }
    try record(Filter(authors: [one], kinds: kinds), 0...10, on: Fix.relayA, by: account)
    try record(Filter(authors: [one], kinds: kinds), 50...60, on: Fix.relayA, by: account)
    try record(Filter(authors: [one, two]), 8...20, on: Fix.relayA, by: account)
    try record(Filter(authors: [two], kinds: [0]), 0...90, on: Fix.relayA, by: account)
    try record(Filter(authors: [one], kinds: kinds), 30...40, on: Fix.relayB, by: account)
    try record(Filter(authors: [two], kinds: kinds), 0...99, on: Fix.relayB, by: other)
    try record(Filter(authors: [two], kinds: kinds), 0...99, on: Fix.relayC, by: account)
    try store.recordFilterShape(Filter(authors: [two], kinds: kinds).shape, relay: Fix.relayB, account: account)

    let relays = [Fix.relayA, Fix.relayB]
    let (read, unreadable) = CoverageSnapshot.load(of: relays, kinds: kinds) {
      try store.storedCoverage(account: account, relays: relays)
    }
    #expect(read == (try CoverageSnapshot.load(from: store, account: account, relays: relays, kinds: kinds)))
    #expect(read.covered(one, on: Fix.relayA) == [0...20, 50...60])
    #expect(read.covered(two, on: Fix.relayA) == [8...20])
    #expect(read.covered(two, on: Fix.relayB).isEmpty && read.covered(two, on: Fix.relayC).isEmpty)
    #expect(unreadable.isEmpty)
  }
}
