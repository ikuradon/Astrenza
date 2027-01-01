import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// "My relays only" (docs/spec.md, "Relays and data"): only the account's own read relays are asked, and they alone say
/// what is missing.
struct OwnRelaysModeTests {
  typealias Fix = SyncFixtures

  static let me = TestSigner(label: "own-mode-account")
  static let (own, second, write) = (RelayURL("wss://own.example"), RelayURL("wss://second.example"), Fix.relayC)
  static let (inbox, boot) = (RelayURL("wss://inbox.example"), RelayURL("wss://boot.example"))
  static let index = RelayURL("wss://purplepag.es")

  static func list(_ tags: [NostrKit.Tag], at createdAt: Int64 = 100) -> Event {
    me.sign(createdAt: createdAt, kind: 10_002, tags: tags, content: "")
  }

  static var rule: ReadRule {
    let messages = me.sign(createdAt: 100, kind: 10_050, tags: [["relay", inbox.string]], content: "")
    return ReadRule(
      mode: .ownRelays, account: me.publicKey,
      lists: [list([["r", own.string], ["r", write.string, "write"]]), messages], bootstrap: [boot, index])
  }

  // MARK: - The rule

  @Test func postsAreAskedOfTheOwnReadRelaysOnly() {
    let posts = [Filter(authors: [Fix.account], kinds: [1])]
    let relays = [Self.own, Self.write, Self.inbox, Self.boot]
    #expect(relays.filter { Self.rule.allows(posts, on: $0) } == [Self.own])
    #expect(relays.filter(ReadRule(mode: .outbox, account: Self.me.publicKey).allowsPosts) == relays)
  }

  /// Each exception on its own relays, and none of them an opening for anything else in the same request.
  @Test func anExceptionIsForItsOwnRequestAlone() {
    let me = Self.me.publicKey
    let wraps = Filter(kinds: [1_059], tagValues: ["p": [me.hex]])
    let record = Filter(authors: [me], kinds: [3])
    let search = Filter(kinds: [1], search: "words")
    #expect(Self.rule.allows([search], on: Self.boot))
    #expect(Self.rule.allows([wraps], on: Self.inbox) && !Self.rule.allows([wraps], on: Self.write))
    #expect(Self.rule.allows([record], on: Self.write) && !Self.rule.allows([record], on: Self.inbox))
    func deletions(of kind: Int) -> Filter {
      Filter(authors: [me], kinds: [5], tagValues: ["a": ["\(kind):\(me.hex):name"]])
    }
    for own in [Filter(authors: [me], kinds: [30_030]), deletions(of: 30_030)] {
      #expect(Self.rule.allows([own], on: Self.write), "\(own)")
      #expect([Self.inbox, Self.boot, Self.index].allSatisfy { !Self.rule.allows([own], on: $0) }, "\(own)")
    }
    let others = [
      Filter(authors: [me], kinds: [5]), deletions(of: 30_023),
      Filter(authors: [me], kinds: [1]), Filter(authors: [Fix.account], kinds: [3]), Filter(authors: [me]),
      Filter(kinds: [1_059], tagValues: ["p": [me.hex, Fix.account.hex]]), Filter(ids: []),
    ]
    for other in others {
      for relay in [Self.inbox, Self.write, Self.boot, Self.index] {
        #expect(!Self.rule.allows([other], on: relay), "\(other) on \(relay)")
        #expect(!Self.rule.allows([search, other], on: relay), "hidden behind a search: \(other)")
      }
    }
  }

  /// The bootstrap relays may be asked for the account's relay list, and the index relays among them for each of its
  /// lists: a list that is changed goes to them. That discovery asks neither once a list is known is its own rule
  /// (`aKnownListLeavesTheBootstrapRelaysAlone`).
  @Test func theBootstrapRelaysMayBeAskedForTheAccountsOwnLists() {
    let list = Filter(authors: [Self.me.publicKey], kinds: [10_002])
    let more = Filter(authors: [Self.me.publicKey], kinds: [3, 10_002])
    let unknown = ReadRule(mode: .ownRelays, account: Self.me.publicKey, bootstrap: [Self.boot, Self.index])
    #expect(!unknown.allows([list], on: Self.own))
    for rule in [unknown, Self.rule] {
      #expect(rule.allows([list], on: Self.boot) && !rule.allows([more], on: Self.boot))
      #expect(rule.allows([more], on: Self.index))
    }
  }

  // MARK: - Discovery

  /// The requests of a discovery, answered from these events, and its result.
  static func discover(_ events: [RelayURL: [Event]], known: [Event] = []) -> ([(RelayURL, [Int])], DiscoveryResult?) {
    var machine = DiscoveryMachine(
      account: me.publicKey, bootstrap: [index, boot], known: known, mode: .ownRelays)
    var queue = machine.handle(.start, now: .zero)
    var asked: [(RelayURL, [Int])] = []
    while !queue.isEmpty {
      switch queue.removeFirst() {
      case .submit(let relay, let spec):
        asked.append((relay, spec.filters.flatMap { $0.kinds ?? [] }))
        let answer = spec.filters.flatMap { filter in (events[relay] ?? []).filter(filter.matches) }
        queue += machine.handle(.events(spec.id, answer), now: .zero)
        queue += machine.handle(.finished(spec.id), now: .zero)
      case .lookupNIP05: Issue.record("a follow's domain was asked")
      case .finished(let result): return (asked, result)
      default: continue
      }
    }
    return (asked, nil)
  }

  static let follows = me.sign(createdAt: 50, kind: 3, tags: [["p", Fix.account.hex]], content: "")

  /// A device that knows nothing of the account finds the list on the bootstrap relays, and the rest on the relays it
  /// names. What the bootstrap relays have beside it is not asked for.
  @Test func aNewDeviceFindsTheListAndThenAsksTheOwnRelays() {
    let old = Self.list([["r", Self.own.string, "read"]], at: 10)
    let newer = Self.list(
      [["r", Self.own.string, "read"], ["r", Self.second.string, "read"], ["r", Self.write.string, "write"]], at: 20)
    let (asked, result) = Self.discover([
      Self.boot: [old, Self.follows], Self.own: [newer], Self.second: [Self.follows],
    ])
    #expect(asked.map(\.0) == [Self.index, Self.boot, Self.own, Self.second])
    #expect(asked.map(\.1) == [[10_002], [10_002], [0, 3, 10_002], [0, 3, 10_002]])
    #expect(result?.ownReadRelays == [Self.own, Self.second])
    #expect(result?.follows == [Fix.account])
  }

  @Test func aKnownListLeavesTheBootstrapRelaysAlone() {
    let (asked, result) = Self.discover([:], known: [Self.list([["r", Self.own.string]]), Self.follows])
    #expect(asked.map(\.0) == [Self.own])
    #expect(result?.follows == [Fix.account] && result?.ownReadRelays == [Self.own])
  }

  // MARK: - Gaps

  /// Two own read relays, A and B, and an author who writes to neither. One relay has sixty notes of theirs, more than a
  /// resume fetches.
  static func driver(notesOn holder: RelayURL = Fix.relayA) -> SyncDriver {
    var config = Fix.config
    config.mode = .ownRelays
    var driver = SyncDriver(config: config)
    driver.relayEvents[holder] = Fix.notes(0, count: 60, step: 50)
    for relay in [Fix.relayA, Fix.relayB, Fix.relayC] { driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    var setup = Fix.setup([0: [Fix.relayC]])
    setup.ownReadRelays = [Fix.relayA, Fix.relayB]
    driver.send(.start(setup))
    return driver
  }

  static func silent(_ driver: SyncDriver) -> [Event] {
    let rows = driver.machine.homeGaps(unixNow: driver.unix).rows
    return (driver.relayEvents[Fix.relayA] ?? []).filter { note in
      !driver.stored.contains(note.id) && !rows.contains { $0.contains(note.createdAt) }
    }
  }

  /// The empty relay answered for the whole window. That says nothing about what the other one still has: its rest is a
  /// gap, and loading the gap brings it.
  @Test func anEmptyOwnRelayDoesNotHideWhatAnotherStillHas() throws {
    var driver = Self.driver()
    #expect(Self.silent(driver).isEmpty)
    let row = try #require(driver.machine.homeGaps(unixNow: driver.unix).rows.first)
    driver.send(.fillGap(GapFillRequest(row)))
    #expect(driver.stored.count == 60)
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows.isEmpty)
  }

  /// What only other relays have is no gap: the own relays answered, and they are all that counts.
  @Test func whatOnlyOtherRelaysHaveIsNoGap() {
    let driver = Self.driver(notesOn: Fix.relayC)
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows.isEmpty)
    #expect(driver.stored.isEmpty && driver.answered[Fix.relayC] == nil)
    #expect(driver.machine.homeFloor == driver.machine.windowStart, "the end starts here, and asks the own relays")
  }

  /// An own relay goes away: the time since is no gap while another one runs, and neither is what it had not given
  /// forgotten.
  @Test func anOwnRelayThatIsAwayKeepsItsGapAndMakesNoNewOne() {
    var driver = Self.driver()
    let before = driver.machine.homeGaps(unixNow: driver.unix).rows
    #expect(!before.isEmpty)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting)))
    driver.unix += 600
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows == before)
  }
}
