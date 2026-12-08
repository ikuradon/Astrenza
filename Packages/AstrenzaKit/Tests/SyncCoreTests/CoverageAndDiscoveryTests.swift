import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

private let followA = TestSigner(label: "discovery-follow-a")
private let followB = TestSigner(label: "discovery-follow-b")
private let followC = TestSigner(label: "discovery-follow-c")
private let followD = TestSigner(label: "discovery-follow-d")
private let account = TestSigner(label: "discovery-account")

struct DiscoveryRun {
  let result: DiscoveryResult?
  let submitted: [(RelayURL, RequestSpec)]
  let lookups: [PublicKey]
}

/// Coverage per author, gaps, and the discovery plan's phases (synthetic data, R12).
struct CoverageAndDiscoveryTests {
  typealias Fix = SyncFixtures

  static func interval(_ relay: RelayURL, _ authors: [Int], kinds: [Int]? = [1, 6], _ range: ClosedRange<Int64>)
    -> CoverageInterval
  {
    CoverageInterval(
      relay: relay, shape: Filter(authors: authors.map { Fix.authors[$0].publicKey }, kinds: kinds).shape,
      since: range.lowerBound, until: range.upperBound)
  }

  @Test func coverageIsKeptPerAuthorForShapesThatCoverTheHomeKinds() {
    var snapshot = CoverageSnapshot(kinds: [6, 1])
    snapshot.record(Self.interval(Fix.relayA, [0, 1], 100...200))
    snapshot.record(Self.interval(Fix.relayA, [0], kinds: nil, 201...300))
    snapshot.record(Self.interval(Fix.relayA, [1], kinds: [1], 201...300))
    snapshot.record(
      CoverageInterval(
        relay: Fix.relayA,
        shape: Filter(authors: [Fix.authors[1].publicKey], kinds: [1, 6], tagValues: ["t": ["x"]]).shape,
        since: 201, until: 300))
    #expect(snapshot.covered(Fix.authors[0].publicKey, on: Fix.relayA) == [100...300])
    #expect(snapshot.covered(Fix.authors[1].publicKey, on: Fix.relayA) == [100...200])
    #expect(snapshot.upper(of: [Fix.authors[0].publicKey, Fix.authors[1].publicKey], on: Fix.relayA) == 200)
    #expect(snapshot.upper(of: [Fix.authors[2].publicKey], on: Fix.relayA) == nil)
  }

  @Test func coverageLoadsFromTheStoreProtocols() throws {
    var store = InMemoryStore()
    let interval = Self.interval(Fix.relayB, [2], 50...80)
    store.recordFilterShape(interval.shape, relay: Fix.relayB, account: Fix.account)
    store.recordCompleted(interval, account: Fix.account)
    store.recordCompleted(Self.interval(Fix.relayB, [2], 10...20), account: TestSigner(label: "sync-other").publicKey)
    let snapshot = try CoverageSnapshot.load(from: store, account: Fix.account, relays: [Fix.relayB], kinds: [1, 6])
    #expect(snapshot.covered(Fix.authors[2].publicKey, on: Fix.relayB) == [50...80])
  }

  @Test func gapsShowUncoveredRangesAndListAuthorsNoRouteCanServe() {
    let routes = Fix.routes([0: [Fix.relayA, Fix.relayB], 1: [Fix.relayC], 2: [Fix.relayA]])
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: [0, 1, 2].map { Fix.authors[$0].publicKey }, routes: routes, cannotServe: [Fix.relayC], budget: 5))
    var snapshot = CoverageSnapshot(kinds: [1, 6])
    snapshot.record(Self.interval(Fix.relayB, [0], 100...150))
    snapshot.record(Self.interval(Fix.relayA, [0], 140...200))
    snapshot.record(Self.interval(Fix.relayA, [2], 100...120))
    let report = GapReport.compute(plan: plan, routes: routes, coverage: snapshot, window: 100...200)
    #expect(report.missing[Fix.authors[0].publicKey] == nil, "two relays together cover the window")
    #expect(report.missing[Fix.authors[2].publicKey] == [121...200])
    #expect(report.listed == [Fix.authors[1].publicKey: .cannotServe])
    #expect(report.rows == [121...200])
  }

  @Test func subtractingRanges() {
    #expect(GapReport.subtract([], from: 1...10) == [1...10])
    #expect(GapReport.subtract([3...4, 6...20], from: 1...10) == [1...2, 5...5])
    #expect(GapReport.subtract([0...10], from: 1...10) == [])
    #expect(GapReport.subtract([12...20], from: 1...10) == [1...10])
  }

  // MARK: - Discovery

  /// Runs discovery against fixed events per relay; `nip05` answers lookups.
  static func discover(
    _ events: [RelayURL: [Event]], nip05: [PublicKey: [String]], known: [Event] = [],
    ignoresSince: Bool = false, down: Set<RelayURL> = []
  ) -> DiscoveryRun {
    var machine = DiscoveryMachine(account: account.publicKey, known: known)
    var queue = machine.handle(.start, now: .zero)
    var submitted: [(RelayURL, RequestSpec)] = []
    var lookups: [PublicKey] = []
    while !queue.isEmpty {
      let command = queue.removeFirst()
      switch command {
      case .submit(let relay, let spec):
        submitted.append((relay, spec))
        if down.contains(relay) {
          queue += machine.handle(.failed(spec.id), now: .zero)
          continue
        }
        let answer = spec.filters.flatMap { filter in
          var filter = filter
          if ignoresSince { filter.since = nil }
          return (events[relay] ?? []).filter(filter.matches)
        }
        queue += machine.handle(.events(spec.id, answer), now: .zero)
        queue += machine.handle(.finished(spec.id), now: .zero)
      case .lookupNIP05(let authors):
        lookups = authors
        for author in authors { queue += machine.handle(.nip05(author, relays: nip05[author]), now: .zero) }
      case .finished(let result): return DiscoveryRun(result: result, submitted: submitted, lookups: lookups)
      default: continue
      }
    }
    return DiscoveryRun(result: nil, submitted: submitted, lookups: lookups)
  }

  @Test func discoveryWalksAllFourStepsAndDoesNotFetchWhatItHas() throws {
    let follows = [followA, followB, followC, followD].map(\.publicKey)
    let contacts = account.sign(
      createdAt: 100, kind: 3, tags: follows.map { ["p", $0.hex] }, content: "")
    let ownList = account.sign(
      createdAt: 100, kind: 10_002,
      tags: [["r", "wss://own-read.example", "read"], ["r", "wss://own-write.example", "write"]],
      content: "")
    let listA = followA.sign(createdAt: 50, kind: 10_002, tags: [["r", "wss://a-out.example"]], content: "")
    let legacyB = followB.sign(createdAt: 60, kind: 3, tags: [], content: #"{"wss://b-legacy.example":{"write":true}}"#)
    let profileC = followC.sign(createdAt: 70, kind: 0, tags: [], content: #"{"nip05":"c@example.com"}"#)
    let index = BootstrapRelays.indexes[0]
    let damus = RelayURL("wss://relay.damus.io")
    let events: [RelayURL: [Event]] = [
      damus: [contacts, ownList, profileC], index: [listA, legacyB],
    ]
    let run = Self.discover(events, nip05: [followC.publicKey: ["wss://c-nip05.example"]])
    let result = try #require(run.result)
    #expect(result.follows == follows)
    #expect(result.ownReadRelays == ["wss://own-read.example"])
    #expect(result.routes[followA.publicKey]?.source == .relayList)
    #expect(result.routes[followB.publicKey]?.source == .contactList)
    #expect(
      result.routes[followC.publicKey]
        == AuthorRoute(author: followC.publicKey, relays: ["wss://c-nip05.example"], source: .nip05))
    #expect(result.routes[followD.publicKey]?.source == .bootstrap)
    #expect(result.routes[followD.publicKey]?.relays.contains(where: BootstrapRelays.isIndex) == false)
    #expect(Set(run.lookups) == [followC.publicKey, followD.publicKey])
    // Phases: the account's three kinds, every follow's 10002, then kind 3 for B, C, D only, then kind 0 for C, D only;
    // each followee phase asks purplepag.es, then directory.yabu.me, then the other six relays, for the misses only.
    let kinds = run.submitted.map { $0.1.filters.compactMap(\.kinds).flatMap { $0 } }
    #expect(run.submitted.count == 4 * BootstrapRelays.defaults.count)
    func authors(ofKind kind: Int) -> Set<Set<PublicKey>> {
      Set(
        run.submitted.filter { $0.1.filters.count == 1 && $0.1.filters[0].kinds == [kind] }.map {
          Set($0.1.filters[0].authors ?? [])
        })
    }
    let bcd = Set([followB, followC, followD].map(\.publicKey))
    let cd = Set([followC, followD].map(\.publicKey))
    #expect(authors(ofKind: 10_002) == [Set(follows), bcd], "A's relay list came from the first index")
    #expect(authors(ofKind: 3) == [bcd, cd], "B's kind 3 came from the first index")
    #expect(authors(ofKind: 0) == [cd])
    #expect(kinds.allSatisfy { !$0.isEmpty })
    #expect(
      Set(run.submitted.map(\.0)) == Set(BootstrapRelays.defaults), "the discovery plan uses only bootstrap relays")
  }

  @Test func discoveryEndsAtTheNIP05Deadline() {
    var machine = DiscoveryMachine(account: account.publicKey, bootstrap: [RelayURL("wss://yabu.me")])
    var commands = machine.handle(.start, now: .zero)
    let contacts = account.sign(createdAt: 100, kind: 3, tags: [["p", followD.publicKey.hex]], content: "")
    var deadline: Instant?
    while let command = commands.first {
      commands.removeFirst()
      switch command {
      case .submit(_, let spec):
        let answer = spec.filters.contains { $0.kinds == [3] && $0.authors == [account.publicKey] } ? [contacts] : []
        commands += machine.handle(.events(spec.id, answer), now: .zero)
        commands += machine.handle(.finished(spec.id), now: .zero)
      case .scheduleTimer(let at): deadline = at
      default: continue
      }
    }
    #expect(machine.phase == .nip05 && deadline == .zero + .seconds(10))
    let done = machine.handle(.timer, now: .zero + .seconds(10))
    guard case .finished(let result) = done.first else {
      Issue.record("no result")
      return
    }
    #expect(result.routes[followD.publicKey]?.source == .bootstrap)
  }
}

/// The index relays (owner decision 2026-12-08): purplepag.es first, directory.yabu.me for its misses, then the other
/// bootstrap relays; never a route.
struct DiscoveryIndexOrderTests {
  static let purple = BootstrapRelays.indexes[0]
  static let directory = BootstrapRelays.indexes[1]
  static let damus = RelayURL("wss://relay.damus.io")

  static func list(_ signer: TestSigner, _ relay: String) -> Event {
    signer.sign(createdAt: 50, kind: 10_002, tags: [["r", relay]], content: "")
  }

  /// The relays and authors of the kind 10002 fetches for the followees, in the order they went out.
  static func relayListSteps(_ run: DiscoveryRun) -> [(RelayURL, Set<PublicKey>)] {
    run.submitted.compactMap { relay, spec in
      guard spec.filters.count == 1, spec.filters[0].kinds == [10_002], spec.filters[0].authors != [account.publicKey]
      else { return nil }
      return (relay, Set(spec.filters[0].authors ?? []))
    }
  }

  /// Review r1 F6: index relays in the account's own list are not own read relays, and a followee's list naming them
  /// never routes there.
  @Test func indexRelaysAreNeitherOwnReadRelaysNorRoutes() throws {
    let contacts = account.sign(createdAt: 100, kind: 3, tags: [["p", followA.publicKey.hex]], content: "")
    let ownList = account.sign(
      createdAt: 100, kind: 10_002,
      tags: [["r", "wss://purplepag.es"], ["r", "wss://directory.yabu.me", "read"], ["r", "wss://own.example"]],
      content: "")
    let listA = followA.sign(
      createdAt: 50, kind: 10_002, tags: [["r", "wss://directory.yabu.me"], ["r", "wss://a-out.example"]], content: "")
    let run = CoverageAndDiscoveryTests.discover(
      [Self.damus: [contacts, ownList], Self.purple: [listA]], nip05: [:])
    let result = try #require(run.result)
    #expect(result.ownReadRelays == ["wss://own.example"])
    #expect(result.routes[followA.publicKey]?.relays == ["wss://a-out.example"])
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: result.follows, routes: result.routes, ownReadRelays: result.ownReadRelays, budget: 8))
    #expect(!plan.relays.contains(where: BootstrapRelays.isIndex))
  }

  @Test func missesGoToTheNextIndexThenToTheOtherRelays() throws {
    let follows = [followA, followB, followC, followD]
    let contacts = account.sign(createdAt: 100, kind: 3, tags: follows.map { ["p", $0.publicKey.hex] }, content: "")
    let events: [RelayURL: [Event]] = [
      Self.damus: [contacts, Self.list(followC, "wss://c-out.example")],
      Self.purple: [Self.list(followA, "wss://a-out.example")],
      Self.directory: [Self.list(followB, "wss://b-out.example")],
    ]
    let run = CoverageAndDiscoveryTests.discover(events, nip05: [:])
    let steps = Self.relayListSteps(run)
    let others = BootstrapRelays.defaults.filter { !BootstrapRelays.isIndex($0) }
    #expect(steps.count == 2 + others.count)
    #expect(steps[0].0 == Self.purple && steps[0].1 == Set(follows.map(\.publicKey)))
    #expect(steps[1].0 == Self.directory && steps[1].1 == Set([followB, followC, followD].map(\.publicKey)))
    #expect(steps.dropFirst(2).map(\.0) == others)
    #expect(steps.dropFirst(2).allSatisfy { $0.1 == Set([followC, followD].map(\.publicKey)) })
    let result = try #require(run.result)
    #expect(result.routes[followA.publicKey]?.relays == ["wss://a-out.example"])
    #expect(result.routes[followB.publicKey]?.relays == ["wss://b-out.example"])
    #expect(result.routes[followC.publicKey]?.relays == ["wss://c-out.example"])
    for route in result.routes.values {
      #expect(!route.relays.contains(where: BootstrapRelays.isIndex), "an index relay is never a route")
    }
  }

  @Test func whenTheFirstIndexAnswersForEveryoneNothingElseIsAsked() {
    let contacts = account.sign(createdAt: 100, kind: 3, tags: [["p", followA.publicKey.hex]], content: "")
    let events: [RelayURL: [Event]] = [
      Self.damus: [contacts], Self.purple: [Self.list(followA, "wss://a-out.example")],
    ]
    let run = CoverageAndDiscoveryTests.discover(events, nip05: [:])
    #expect(Self.relayListSteps(run).map(\.0) == [Self.purple])
    // A has a route: no kind 3 or kind 0 phase.
    #expect(run.submitted.count == BootstrapRelays.defaults.count + 1)
  }

  @Test func aListWithoutIndexRelaysAsksEveryRelayAtOnce() {
    let bootstrap: [RelayURL] = ["wss://yabu.me", "wss://nos.lol"]
    let machine = DiscoveryMachine(account: account.publicKey, bootstrap: bootstrap)
    #expect(machine.steps == [bootstrap])
    let reordered = DiscoveryMachine(
      account: account.publicKey, bootstrap: ["wss://nos.lol", Self.directory, "wss://yabu.me", Self.purple])
    #expect(reordered.steps == [[Self.purple], [Self.directory], ["wss://nos.lol", "wss://yabu.me"]])
    #expect(DiscoveryMachine(account: account.publicKey, bootstrap: [Self.directory]).steps == [[Self.directory]])
  }
}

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
