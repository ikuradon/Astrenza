import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

private let followA = TestSigner(label: "discovery-follow-a")
private let followB = TestSigner(label: "discovery-follow-b")
private let account = TestSigner(label: "discovery-account")

/// The cheap refetch (owner decision 2026-12-08): known versions are asked for with `since` = `created_at` + 1, and an
/// empty answer keeps them.
struct DiscoveryRefetchTests {
  static let damus = RelayURL("wss://relay.damus.io")
  static let purple = BootstrapRelays.indexes[0]
  static let directory = BootstrapRelays.indexes[1]

  static let contacts = account.sign(
    createdAt: 400, kind: 3, tags: [followA, followB].map { ["p", $0.publicKey.hex] }, content: "")
  static let storedListA = followA.sign(
    createdAt: 500, kind: 10_002, tags: [["r", "wss://a-stored.example"]], content: "")

  /// The (since, authors) of the filters of a kind, in the order they went out, without the account's.
  static func filters(_ run: DiscoveryRun, kind: Int, relay: RelayURL? = nil) -> [(Int64?, Set<PublicKey>)] {
    run.submitted.filter { relay == nil || $0.0 == relay }.flatMap { _, spec in
      spec.filters.filter { $0.kinds == [kind] && $0.authors != [account.publicKey] }.map {
        ($0.since, Set($0.authors ?? []))
      }
    }
  }

  @Test func knownVersionsAreAskedWithSinceAndAnEmptyAnswerKeepsThem() throws {
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts]], nip05: [:], known: [Self.contacts, Self.storedListA])
    // The account's kind 3 is known: asked from just after it; its kinds 0 and 10002 are not.
    let accountFilters = run.submitted.first { $0.0 == Self.damus }?.1.filters ?? []
    #expect(accountFilters.map(\.since) == [nil, 401, nil])
    // A's relay list is known: one filter with since 501 on the first index; B has none and is asked without one.
    let first = Self.filters(run, kind: 10_002, relay: Self.purple)
    #expect(first.count == 2)
    #expect(first.contains { $0.0 == nil && $0.1 == [followB.publicKey] })
    #expect(first.contains { $0.0 == 501 && $0.1 == [followA.publicKey] })
    // Unchanged: A is never asked again, only B goes on to the next steps.
    #expect(Self.filters(run, kind: 10_002).filter { $0.1.contains(followA.publicKey) }.count == 1)
    let result = try #require(run.result)
    #expect(result.follows == [followA, followB].map(\.publicKey))
    #expect(result.routes[followA.publicKey]?.relays == ["wss://a-stored.example"])
    #expect(result.routes[followA.publicKey]?.source == .relayList)
  }

  @Test func aNewerVersionReplacesTheKnownOne() throws {
    let newer = followA.sign(createdAt: 900, kind: 10_002, tags: [["r", "wss://a-new.example"]], content: "")
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts], Self.purple: [newer]], nip05: [:], known: [Self.storedListA])
    #expect(try #require(run.result).routes[followA.publicKey]?.relays == ["wss://a-new.example"])
  }

  @Test func aRelayThatIgnoresSinceCannotTurnBackTheKnownVersion() throws {
    let older = followA.sign(createdAt: 100, kind: 10_002, tags: [["r", "wss://a-old.example"]], content: "")
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts], Self.purple: [older, Self.storedListA]], nip05: [:],
      known: [Self.storedListA], ignoresSince: true)
    #expect(try #require(run.result).routes[followA.publicKey]?.relays == ["wss://a-stored.example"])
  }

  /// Review r1 F5: purplepag.es is down. A failed fetch is no answer: the known authors are asked of directory.yabu.me
  /// (still with `since`), where an empty answer means unchanged.
  @Test func aFailedFetchLeavesKnownAuthorsMissingForTheNextIndex() throws {
    let storedListB = followB.sign(createdAt: 600, kind: 10_002, tags: [["r", "wss://b-stored.example"]], content: "")
    let newerA = followA.sign(createdAt: 900, kind: 10_002, tags: [["r", "wss://a-new.example"]], content: "")
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts], Self.directory: [newerA]], nip05: [:],
      known: [Self.contacts, Self.storedListA, storedListB], down: [Self.purple])
    let directory = Self.filters(run, kind: 10_002, relay: Self.directory)
    #expect(directory.count == 2)
    #expect(directory.contains { $0.0 == 501 && $0.1 == [followA.publicKey] })
    #expect(directory.contains { $0.0 == 601 && $0.1 == [followB.publicKey] })
    // directory.yabu.me answered for both: nobody is asked of the other relays.
    #expect(Self.filters(run, kind: 10_002, relay: Self.damus).isEmpty)
    let result = try #require(run.result)
    #expect(result.routes[followA.publicKey]?.relays == ["wss://a-new.example"])
    #expect(result.routes[followB.publicKey]?.relays == ["wss://b-stored.example"])
  }

  @Test func whenEveryRelayFailsTheKnownVersionStays() throws {
    let relays = Set(BootstrapRelays.defaults).subtracting([Self.damus])
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts]], nip05: [:], known: [Self.contacts, Self.storedListA], down: relays)
    // Asked of every step, and of damus (which answers) last.
    #expect(Set(Self.filters(run, kind: 10_002).filter { $0.1.contains(followA.publicKey) }.map(\.0)) == [501])
    #expect(!Self.filters(run, kind: 10_002, relay: Self.damus).isEmpty)
    #expect(try #require(run.result).routes[followA.publicKey]?.relays == ["wss://a-stored.example"])
  }

  /// Review r1 F7: forty followees with known lists of different seconds make forty `since` groups; no fetch carries
  /// more than 16 filters, and every followee is still asked once per relay of the step.
  @Test func aFetchCarriesAtMostSixteenFilters() throws {
    let follows = (0..<40).map { TestSigner(label: "discovery-many-\($0)") }
    let contacts = account.sign(createdAt: 100, kind: 3, tags: follows.map { ["p", $0.publicKey.hex] }, content: "")
    let known = follows.enumerated().map { index, signer in
      signer.sign(createdAt: Int64(1000 + index), kind: 10_002, tags: [["r", "wss://stored.example"]], content: "")
    }
    let run = CoverageAndDiscoveryTests.discover([Self.damus: [contacts]], nip05: [:], known: known + [contacts])
    #expect(run.submitted.allSatisfy { $0.1.filters.count <= 16 })
    let followees = run.submitted.filter { $0.1.filters.first?.authors != [account.publicKey] }
    let first = followees.filter { $0.0 == Self.purple }
    #expect(first.map(\.1.filters.count) == [16, 16, 8])
    let asked = first.flatMap { $0.1.filters.flatMap { $0.authors ?? [] } }
    #expect(asked.count == 40 && Set(asked) == Set(follows.map(\.publicKey)))
    // Every part was answered (empty: unchanged), so no later step asks for them.
    #expect(followees.count == 3, "no later step")
    let routes = try #require(run.result).routes
    #expect(follows.allSatisfy { routes[$0.publicKey]?.source == .relayList })
  }

  /// Review r1 F2: a stored version at the last second must not overflow `since`.
  @Test func aKnownVersionAtTheLastSecondSaturatesSince() {
    let far = followA.sign(createdAt: .max, kind: 10_002, tags: [["r", "wss://far.example"]], content: "")
    let own = account.sign(createdAt: .max, kind: 0, tags: [], content: "{}")
    var machine = DiscoveryMachine(account: account.publicKey, known: [far, own])
    let commands = machine.handle(.start, now: .zero)
    let sinces = commands.compactMap { command -> [Int64?]? in
      if case .submit(_, let spec) = command { spec.filters.map(\.since) } else { nil }
    }
    #expect(sinces.first == [.max, nil, nil])
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [Self.contacts]], nip05: [:], known: [far, Self.contacts])
    #expect(Self.filters(run, kind: 10_002).contains { $0.0 == .max && $0.1 == [followA.publicKey] })
    #expect(run.result?.routes[followA.publicKey]?.relays == ["wss://far.example"])
  }

  @Test func withoutKnownVersionsNoFilterHasSince() {
    let run = CoverageAndDiscoveryTests.discover([Self.damus: [Self.contacts]], nip05: [:])
    #expect(run.submitted.allSatisfy { $0.1.filters.allSatisfy { $0.since == nil } })
  }
}
