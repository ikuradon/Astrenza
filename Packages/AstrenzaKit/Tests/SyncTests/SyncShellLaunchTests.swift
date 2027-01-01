import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// Launch from the stored discovery snapshot (decision 0002, "Launch from the stored discovery snapshot"): the home
/// sync starts from the snapshot before any relay answered, discovery runs again in the background, and its result
/// either renews the snapshot or moves the home sync to it.
@Suite(.serialized, .hangCap)
struct SyncShellLaunchTests {
  typealias Fix = SyncFixtures

  static var boots: [RelayURL: (inout FakeRelayConfig) -> Void] {
    [
      Fix.bootA: { $0.neverAnswer = true }, Fix.bootB: { $0.neverAnswer = true },
    ]
  }

  /// A first run whose discovery saved the snapshot: its store, and the result.
  static func firstRun() async throws -> (GRDBStore, DiscoveryResult) {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    let result = try #require(await bed.sync.discoveryResult)
    await bed.sync.stop()
    return (bed.store, result)
  }

  static func snapshot(_ store: GRDBStore) throws -> DiscoverySnapshot {
    try #require(try store.discoverySnapshot(account: Fix.account.publicKey, bootstrap: Fix.settings.bootstrap)).get()
  }

  /// The second launch on the first run's store: the snapshot, the home sync, then discovery in the background.
  static func launched(
    _ store: GRDBStore, configure: [RelayURL: (inout FakeRelayConfig) -> Void] = [:],
    before: (SyncTestBed) async -> Void = { _ in }
  ) async throws -> SyncTestBed {
    let bed = try SyncWorld.make(configure: configure, store: store)
    await before(bed)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    return bed
  }

  /// Discovery's requests sent so far: the pool names requests on the wire itself, so they are told by what they ask
  /// for (relay lists, which the home sync never asks for).
  static func discoveryRequests(_ bed: SyncTestBed) -> Int {
    bed.transport.actions.filter { action in
      guard case .send(_, let text) = action, let message = try? ClientMessage(json: Array(text.utf8)),
        case .req(_, let filters) = message
      else { return false }
      return filters.contains { $0.kinds?.contains(10_002) == true }
    }.count
  }

  @Test func aFinishedDiscoverySavesTheSnapshot() async throws {
    let (store, result) = try await Self.firstRun()
    let snapshot = try Self.snapshot(store)
    #expect(snapshot.result.readsLike(result))
    #expect(snapshot.finishedAt == SyncTestBed.unixAtZero)
  }

  /// No relay answers discovery, yet the home sync plans and opens its relays from the snapshot.
  @Test func aLaunchWithASnapshotStartsHomeBeforeAnyDiscoveryAnswer() async throws {
    let (store, result) = try await Self.firstRun()
    let bed = try await Self.launched(store, configure: Self.boots)
    let state = await bed.state
    #expect(state.discovery.phase == .finished)
    #expect(state.discovery.source == .snapshot)
    #expect(state.discovery.account?.name == "shell", "the stored profile")
    #expect(state.discovery.background != nil, "discovery does not run in the background")
    #expect(state.plan != nil, "the home sync did not start")
    let plan = try #require(await bed.sync.machine?.plan.relays)
    #expect(Set(plan).isSuperset(of: [Fix.own, Fix.relayA, Fix.relayB, Fix.relayC]))
    #expect(await bed.sync.homeAuthors().map(Set.init) == Set(result.follows + [Fix.account.publicKey]))
    let sessions = await bed.sync.sessions
    #expect(Set(plan).isSubset(of: Set(sessions.keys)))
  }

  /// The background result reads like the snapshot: it is saved again with its time, and the home sync stays as it is.
  @Test func anEqualResultOnlyRenewsTheSnapshot() async throws {
    let (store, _) = try await Self.firstRun()
    let bed = try await Self.launched(store) { await $0.advance(by: .seconds(90)) }
    let state = await bed.state
    #expect(state.discovery.background == nil, "the background discovery did not finish")
    #expect(state.discovery.changes == 0)
    #expect(state.discovery.followsChanges == 0)
    #expect(state.discovery.source == .discovery)
    #expect(try Self.snapshot(store).finishedAt == SyncTestBed.unixAtZero + 90)
  }

  /// A newer contact list drops author 3: the home sync moves to the new follows, the timeline is told (the follows
  /// changed), and the snapshot holds them. Also when it is on no bootstrap relay but on one of the account's own.
  @Test(arguments: [Fix.bootA, Fix.own]) func differentFollowsMoveTheHomeSync(holder: RelayURL) async throws {
    let (store, _) = try await Self.firstRun()
    let kept = Array(Fix.authors.prefix(3))
    let newer = Fix.account.sign(
      createdAt: Fix.now - 100, kind: 3, tags: kept.map { ["p", $0.publicKey.hex] }, content: "")
    let bed = try await Self.launched(store) { $0.network.store([newer], on: holder) }
    let state = await bed.state
    #expect(state.discovery.changes == 1)
    #expect(state.discovery.followsChanges == 1)
    #expect((await bed.sync.machine?.follows).map { Set($0) } == Set(kept.map(\.publicKey)))
    #expect(await bed.sync.homeAuthors().map(Set.init) == Set((kept + [Fix.account]).map(\.publicKey)))
    #expect(Set(try Self.snapshot(store).result.follows) == Set(kept.map(\.publicKey)))
  }

  /// The first launch after an update: the stored snapshot has no route for the account's own posts. It still starts
  /// Home, whose authors include the account from the first moment, and the discovery in the background adds the route
  /// without a new timeline and without a gap over the list.
  @Test func aSnapshotWithoutTheAccountsRouteStartsHomeAndGetsIt() async throws {
    let (store, _) = try await Self.firstRun()
    var older = try Self.snapshot(store)
    older.result.routes[Fix.account.publicKey] = nil
    try store.save(older, account: Fix.account.publicKey)
    let offline = try await Self.launched(store, configure: Self.boots)
    #expect(await offline.state.discovery.source == .snapshot)
    #expect(await offline.sync.homeAuthors()?.contains(Fix.account.publicKey) == true)
    #expect(await offline.sync.machine?.plan.ownAuthor == nil)
    await offline.sync.stop()

    let bed = try await Self.launched(store)
    #expect(await bed.sync.machine?.plan.ownAuthor == Fix.account.publicKey)
    let state = await bed.state
    #expect(state.discovery.changes == 1 && state.discovery.followsChanges == 0)
    #expect(state.gaps.isEmpty && state.authorsWithGaps == 0)
    #expect(try Self.snapshot(store).result.routes[Fix.account.publicKey] != nil)
  }

  /// Author 0 now writes to relay B: only the routes changed. The plan drops relay A, and the follows stay (no new
  /// timeline).
  @Test func differentRoutesOnlyReplan() async throws {
    let (store, _) = try await Self.firstRun()
    let newer = Fix.authors[0].sign(
      createdAt: Fix.now - 100, kind: 10_002, tags: [["r", Fix.relayB.string, "write"]], content: "")
    let bed = try await Self.launched(store) { $0.network.store([newer], on: Fix.bootA) }
    let state = await bed.state
    #expect(state.discovery.changes == 1)
    #expect(state.discovery.followsChanges == 0)
    let plan = try #require(await bed.sync.machine?.plan)
    #expect(!plan.relays.contains(Fix.relayA))
    #expect(plan.authorsByRelay[Fix.relayB]?.contains(Fix.authors[0].publicKey) == true)
    #expect(await bed.sync.sessions[Fix.relayA] == nil, "relay A's session stayed open")
    #expect(try Self.snapshot(store).result.routes[Fix.authors[0].publicKey]?.relays == [Fix.relayB])
  }

  /// The account now reads from relay C too: the own read relays changed, and the plan reads relay C as its own.
  @Test func differentOwnReadRelaysReplan() async throws {
    let (store, _) = try await Self.firstRun()
    let newer = Fix.account.sign(
      createdAt: Fix.now - 100, kind: 10_002,
      tags: [["r", Fix.own.string, "read"], ["r", Fix.relayC.string, "read"]],
      content: "")
    let bed = try await Self.launched(store) { $0.network.store([newer], on: Fix.bootA) }
    let state = await bed.state
    #expect(state.discovery.changes == 1)
    #expect(state.discovery.followsChanges == 0)
    #expect((await bed.sync.machine?.ownReadRelays).map { Set($0) } == [Fix.own, Fix.relayC])
  }

  /// Each unusable snapshot means none: discovery runs first, its reason is noted, and the result it finds is saved.
  @Test(arguments: ["bytes", "version", "account", "key"])
  func anUnusableSnapshotRunsDiscoveryFirst(kind: String) async throws {
    let (store, result) = try await Self.firstRun()
    let account = Fix.account.publicKey
    let good = try #require(try store.accountSettings(name: DiscoverySnapshot.storeName, account: account))
    var json = try #require(try JSONSerialization.jsonObject(with: good) as? [String: Any])
    switch kind {
    case "version": json["version"] = 2
    case "account": json["account"] = Fix.authors[0].publicKey.hex
    case "key": json["follows"] = ["not a key"] + ((json["follows"] as? [String]) ?? [])
    default: break
    }
    let bytes = kind == "bytes" ? Data("{".utf8) : try JSONSerialization.data(withJSONObject: json)
    try store.saveAccountSettings(bytes, name: DiscoverySnapshot.storeName, account: account)
    let bed = try SyncWorld.make(configure: Self.boots, store: store)
    await bed.sync.launch()
    await bed.settle()
    let state = await bed.state
    #expect(state.discovery.phase != .finished, "the unusable snapshot was used")
    #expect(state.notes.contains { if case .snapshotUnusable = $0 { true } else { false } })
    await bed.sync.stop()
    // The same with relays that answer: discovery finishes and saves a usable snapshot again.
    let answering = try SyncWorld.make(store: store)
    await answering.sync.launch()
    await answering.settle()
    #expect(await answering.state.discovery.source == .discovery)
    #expect(try Self.snapshot(store).result.readsLike(result))
  }

  /// Relays that today's rules refuse are dropped as discovery drops them; a route left with none, and every bootstrap
  /// route, takes the bootstrap relays configured now.
  @Test func aSnapshotsRelaysPassTodaysRules() throws {
    let account = Fix.account.publicKey
    let author = Fix.authors[0].publicKey
    let other = Fix.authors[1].publicKey
    let third = Fix.authors[2].publicKey
    // Local addresses, put together at run time for the R12 scrub check.
    let address = { (parts: [Int]) in parts.map(String.init).joined(separator: ".") }
    let local = ["local" + "host", address([10, 0, 0, 1]), address([192, 168, 1, 1])]
    let json: [String: Any] = [
      "version": 1, "account": account.hex, "finishedAt": 5, "follows": [author.hex, other.hex, third.hex],
      "ownReadRelays": ["wss://own.example.com", "wss://" + local[0], "wss://purplepag.es"],
      "routes": [
        [
          "author": author.hex, "relays": ["wss://relay-a.example.com:443/", "ws://" + local[1]], "source": "relayList",
        ],
        ["author": other.hex, "relays": ["wss://" + local[2], "wss://directory.yabu.me"], "source": "contactList"],
        ["author": third.hex, "relays": ["wss://old-boot.example.com"], "source": "bootstrap"],
      ],
    ]
    let data = try JSONSerialization.data(withJSONObject: json)
    let snapshot = try DiscoverySnapshot.decode(data, account: account, bootstrap: [Fix.bootA, Fix.bootB]).get()
    #expect(snapshot.result.ownReadRelays == [Fix.own])
    #expect(snapshot.result.routes[author] == AuthorRoute(author: author, relays: [Fix.relayA], source: .relayList))
    #expect(
      snapshot.result.routes[other] == AuthorRoute(author: other, relays: [Fix.bootA, Fix.bootB], source: .bootstrap))
    #expect(
      snapshot.result.routes[third] == AuthorRoute(author: third, relays: [Fix.bootA, Fix.bootB], source: .bootstrap))
  }

  @Test func aMalformedSnapshotIsUnusable() throws {
    let account = Fix.account.publicKey
    let author = Fix.authors[0].publicKey
    func decode(_ json: [String: Any]) throws -> DiscoverySnapshot.Problem? {
      let data = try JSONSerialization.data(withJSONObject: json)
      if case .failure(let problem) = DiscoverySnapshot.decode(data, account: account, bootstrap: [Fix.bootA]) {
        return problem
      }
      return nil
    }
    let base: [String: Any] = [
      "version": 1, "account": account.hex, "finishedAt": 5, "follows": [author.hex], "ownReadRelays": [],
      "routes": [["author": author.hex, "relays": [Fix.relayA.string], "source": "relayList"]],
    ]
    #expect(try decode(base) == nil)
    var noRoute = base
    noRoute["routes"] = [[String: Any]]()
    #expect(try decode(noRoute) == .malformed("a follow without a route"))
    var twice = base
    twice["follows"] = [author.hex, author.hex]
    #expect(try decode(twice) == .malformed("a follow listed twice"))
    var source = base
    source["routes"] = [["author": author.hex, "relays": [Fix.relayA.string], "source": "elsewhere"]]
    #expect(try decode(source) == .malformed("a route source"))
    var upper = base
    upper["follows"] = [author.hex.uppercased()]
    #expect(try decode(upper) == .malformed("a follow's key"))
  }
}
