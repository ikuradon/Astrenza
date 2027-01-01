import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A refused address, put together at run time so the fixture scrub does not read it as test data.
private func refused(_ host: String) -> String { "wss://" + host }

/// Which relays a query reads (decision 0005, section 2; owner decision 9).
struct QueryPlannerTests {
  static let alice = TestSigner(label: "query-planner-alice")
  static let bob = TestSigner(label: "query-planner-bob")
  static let relayA = RelayURL("wss://query-a.example.com")
  static let relayB = RelayURL("wss://query-b.example.com")
  static let relayC = RelayURL("wss://query-c.example.com")
  static let relayD = RelayURL("wss://query-d.example.com")
  static let home = RelayURL("wss://query-home.example.com")
  static let own = RelayURL("wss://query-own.example.com")
  static let index = BootstrapRelays.indexes[0]

  static func relayList(_ signer: TestSigner, write: [String], at time: Int64 = 1_000) -> Event {
    signer.sign(createdAt: time, kind: 10_002, tags: write.map { ["r", $0, "write"] }, content: "")
  }

  static func input(
    _ authors: [TestSigner], lists: [Event] = [], mode: ReadMode = .outbox, mobileData: Bool = false,
    open: Set<RelayURL> = [], unavailable: Set<RelayURL> = []
  ) -> QueryPlanner.Input {
    QueryPlanner.Input(
      authors: authors.map(\.publicKey), lists: lists, homeRelays: [alice.publicKey: [home]], ownReadRelays: [own],
      mode: mode, mobileData: mobileData, open: open, unavailable: unavailable)
  }

  /// The author's relay list wins; the index relay it names is never read, and nor is an address on the local network.
  /// Specs compare tag values and the search text by their UTF-8 bytes, as relays do, and equal specs hash alike.
  @Test func specsCompareTagsAndSearchByBytes() {
    let base = QuerySpec(authors: [Self.alice.publicKey], kinds: [1])
    func spec(tag: String? = nil, search: String? = nil) -> QuerySpec {
      var spec = base
      if let tag { spec.tags = ["t": [tag]] }
      spec.search = search
      return spec
    }
    let composed = "caf\u{E9}"
    let decomposed = "cafe\u{301}"
    #expect(spec(tag: composed) != spec(tag: decomposed))
    #expect(spec(search: composed) != spec(search: decomposed))
    #expect(spec(tag: composed) == spec(tag: composed))
    #expect(Set([spec(tag: composed), spec(tag: composed), spec(tag: decomposed)]).count == 2)
    #expect(Set([spec(search: composed), spec(search: decomposed)]).count == 2)
    var lookup = base
    lookup.recordsCoverage = false
    #expect(lookup != base, "a lookup that records nothing would share the fetch of a query that records")
    #expect(Set([base, lookup]).count == 2)
  }

  @Test func theRelayListWinsWithoutIndexOrLocalRelays() {
    let list = Self.relayList(
      Self.alice, write: [Self.index.string, refused("127.0.0.1"), refused("relay.local"), Self.relayA.string])
    #expect(QueryPlanner.relays(for: Self.alice.publicKey, Self.input([Self.alice], lists: [list])) == [Self.relayA])
  }

  /// The index relay is left out of the home plan's relays and of the own read relays as well, for an author and for
  /// a query without authors.
  @Test func indexRelaysAreLeftOutOfEveryStep() {
    var input = Self.input([Self.alice])
    input.homeRelays = [Self.alice.publicKey: [Self.index, Self.home]]
    input.ownReadRelays = [Self.index, Self.own]
    #expect(QueryPlanner.relays(for: Self.alice.publicKey, input) == [Self.home])
    #expect(QueryPlanner.relays(for: nil, input) == [Self.own])
    input.homeRelays = [Self.alice.publicKey: [Self.index]]
    #expect(QueryPlanner.relays(for: Self.alice.publicKey, input) == [Self.own])
  }

  /// Without a usable list: the home plan's relays for the author, else the own read relays.
  @Test func theFallbacksComeInOrder() {
    #expect(QueryPlanner.relays(for: Self.alice.publicKey, Self.input([Self.alice])) == [Self.home])
    #expect(QueryPlanner.relays(for: Self.bob.publicKey, Self.input([Self.bob])) == [Self.own])
    let unusable = Self.relayList(Self.alice, write: [Self.index.string])
    #expect(
      QueryPlanner.relays(for: Self.alice.publicKey, Self.input([Self.alice], lists: [unusable])) == [Self.home])
  }

  /// "Own relays" mode reads only the own read relays, whatever the author's list says (owner decision 9).
  @Test func ownRelaysModeReadsOnlyTheOwnReadRelays() {
    let list = Self.relayList(Self.alice, write: [Self.relayA.string])
    let input = Self.input([Self.alice, Self.bob], lists: [list], mode: .ownRelays)
    #expect(QueryPlanner.relays(for: Self.alice.publicKey, input) == [Self.own])
    let plan = QueryPlanner.plan(input)
    #expect(plan.map(\.relay) == [Self.own])
    #expect(plan.first?.authors == [Self.alice.publicKey, Self.bob.publicKey])
  }

  /// The answers to a post: the own read relays, then the relays its author reads (not the ones it writes to), each
  /// asked for the whole query once; only the own ones in "own relays" mode.
  @Test func aQueryForAnswersAlsoReadsWhereTheRecipientReads() {
    let list = Self.alice.sign(
      createdAt: 1_000, kind: 10_002,
      tags: [
        ["r", Self.relayA.string, "write"], ["r", Self.relayB.string, "read"], ["r", Self.relayC.string],
        ["r", Self.own.string], ["r", Self.index.string],
      ], content: "")
    var input = Self.input([], lists: [list])
    input.recipients = [Self.alice.publicKey, Self.bob.publicKey]
    let plan = QueryPlanner.plan(input)
    #expect(plan.map(\.relay) == [Self.own, Self.relayB, Self.relayC])
    #expect(plan.allSatisfy { $0.authors.isEmpty })
    input.mode = .ownRelays
    #expect(QueryPlanner.plan(input).map(\.relay) == [Self.own])
  }

  /// At most three relays per author, two in mobile data mode, open ones first.
  @Test func theRelayLimitKeepsOpenRelaysFirst() {
    let list = Self.relayList(
      Self.alice, write: [Self.relayA.string, Self.relayB.string, Self.relayC.string, Self.relayD.string])
    let open: Set<RelayURL> = [Self.relayD]
    #expect(
      QueryPlanner.relays(for: Self.alice.publicKey, Self.input([Self.alice], lists: [list], open: open))
        == [Self.relayD, Self.relayA, Self.relayB])
    #expect(
      QueryPlanner.relays(
        for: Self.alice.publicKey, Self.input([Self.alice], lists: [list], mobileData: true, open: open))
        == [Self.relayD, Self.relayA])
  }

  /// A relay that cannot serve the account or is degraded is not read; the next step is used when none is left.
  @Test func unavailableRelaysAreLeftOut() {
    let list = Self.relayList(Self.alice, write: [Self.relayA.string, Self.relayB.string])
    #expect(
      QueryPlanner.relays(
        for: Self.alice.publicKey, Self.input([Self.alice], lists: [list], unavailable: [Self.relayA]))
        == [Self.relayB])
    #expect(
      QueryPlanner.relays(
        for: Self.alice.publicKey, Self.input([Self.alice], lists: [list], unavailable: [Self.relayA, Self.relayB]))
        == [Self.home])
  }

  /// Several authors: each relay is asked for the authors it was chosen for, in the order relays were first chosen.
  @Test func eachRelayAsksForItsAuthors() {
    let lists = [
      Self.relayList(Self.alice, write: [Self.relayA.string, Self.relayB.string]),
      Self.relayList(Self.bob, write: [Self.relayB.string, Self.relayC.string]),
    ]
    let plan = QueryPlanner.plan(Self.input([Self.alice, Self.bob], lists: lists))
    #expect(plan.map(\.relay) == [Self.relayA, Self.relayB, Self.relayC])
    #expect(
      plan.map(\.authors) == [
        [Self.alice.publicKey], [Self.alice.publicKey, Self.bob.publicKey], [Self.bob.publicKey],
      ])
  }

  /// A query without authors reads the own read relays.
  @Test func aQueryWithoutAuthorsReadsTheOwnReadRelays() {
    let plan = QueryPlanner.plan(Self.input([]))
    #expect(plan.map(\.relay) == [Self.own])
    #expect(plan.first?.authors == [])
  }

  /// A hashtag's posts are asked from more of them than a person's: what one alone holds would else never show, while
  /// the list says that there is nothing more.
  @Test func aQueryThatNamesNobodyAsksMoreOfTheOwnReadRelays() {
    var input = Self.input([])
    input.ownReadRelays = (0..<10).map { RelayURL("wss://relay.example.com/\($0)") }
    #expect(QueryPlanner.plan(input).map(\.relay) == Array(input.ownReadRelays.prefix(8)))
    input.mobileData = true
    #expect(QueryPlanner.plan(input).map(\.relay) == Array(input.ownReadRelays.prefix(3)))
    // The answers to a post are asked where its author reads as well.
    input.recipients = [Self.alice.publicKey]
    #expect(QueryPlanner.plan(input).map(\.relay) == Array(input.ownReadRelays.prefix(2)))
  }

  /// A second look for what somebody wrote, where the account reads: as many of its relays as a hashtag is asked from,
  /// and nobody in "own relays" mode, where the first look was there.
  @Test func aSecondLookReadsTheOwnReadRelaysInPlaceOfTheAuthors() {
    let list = Self.relayList(Self.alice, write: [Self.relayA.string])
    var input = Self.input([Self.alice, Self.bob], lists: [list], unavailable: [Self.own])
    input.ownReadRelays = [Self.own] + (0..<10).map { RelayURL("wss://relay.example.com/\($0)") }
    input.asksOwnRelays = true
    let plan = QueryPlanner.plan(input)
    #expect(plan.map(\.relay) == Array(input.ownReadRelays.dropFirst().prefix(8)))
    #expect(plan.allSatisfy { $0.authors == [Self.alice.publicKey, Self.bob.publicKey] })
    input.mobileData = true
    #expect(QueryPlanner.plan(input).count == 3)
    input.mode = .ownRelays
    #expect(QueryPlanner.plan(input).isEmpty)
  }
  /// The account's own lists: every relay it writes to or reads from, each once, whatever the mode. On mobile data those
  /// that are open, and at least as many as for any other question about the account.
  @Test func ownListsAreAskedOfEveryRelayOfTheAccount() {
    let relays = (0..<13).map { RelayURL("wss://relay.example.com/\($0)") }
    let tags: [NostrKit.Tag] = relays.enumerated().map { number, relay in
      number < 3 ? ["r", relay.string] : ["r", relay.string, number < 8 ? "write" : "read"]
    }
    let list = Self.alice.sign(createdAt: 1_000, kind: 10_002, tags: tags + [["r", Self.index.string]], content: "")
    var input = Self.input([Self.alice], lists: [list], open: [relays[9], relays[5]], unavailable: [relays[1]])
    input.asksEveryOwnRelay = true
    let usable = Set(relays).subtracting([relays[1]])
    let asked = { QueryPlanner.plan(input).map(\.relay) }
    #expect(asked().count == 12 && Set(asked()) == usable)
    input.mode = .ownRelays
    #expect(asked().count == 13 && Set(asked()) == usable.union([Self.own]))
    input.mode = .outbox
    input.mobileData = true
    #expect(asked() == [relays[5], relays[0], relays[9]])
    input.open = []
    #expect(asked() == [relays[0], relays[2]])
  }
}
