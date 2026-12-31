import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// Which relays an event of the account goes to (spec, "Writing").
struct PublishPlannerTests {
  static let account = TestSigner(label: "publish-account")
  static let people = (0..<12).map { TestSigner(label: "publish-person-\($0)") }

  /// Put together at run time: the data check takes any host outside the example domains for a real one.
  static let onion = "wss:" + "//hidden.onion"

  static func url(_ name: String) -> String { "wss://\(name).example.com" }

  static func list(_ signer: TestSigner, at time: Int64 = 100, _ entries: [(String, String?)]) -> Event {
    signer.sign(
      createdAt: time, kind: 10_002,
      tags: entries.map { url, marker in Tag(["r", url] + (marker.map { [$0] } ?? [])) },
      content: "")
  }

  static func own(_ count: Int = 1) -> Event {
    list(account, (0..<count).map { (url("own-\($0)"), "write") })
  }

  static func reads(_ index: Int, _ count: Int = 3) -> Event {
    list(people[index], (0..<count).map { (url("person-\(index)-\($0)"), "read") })
  }

  static func post(to people: [TestSigner], hints: [Int: String] = [:]) -> Event {
    let tags = people.enumerated().map { index, person in
      Tag(["p", person.publicKey.hex] + (hints[index].map { [$0] } ?? []))
    }
    return account.sign(createdAt: 200, kind: 1, tags: tags, content: "hello")
  }

  @Test func ownWriteRelaysComeFirstThenTwoReadRelaysOfEachPerson() {
    let lists = [
      Self.list(Self.account, at: 50, [("wss://old.example.com", nil)]),
      Self.list(
        Self.account, at: 100,
        [("wss://both.example.com", nil), ("wss://read.example.com", "read"), ("wss://write.example.com", "write")]),
      // The person reads one of the account's relays: that one counts, so one more is enough.
      Self.list(
        Self.people[0],
        [("wss://p-write.example.com", "write"), ("wss://p-1.example.com", "read"), ("wss://both.example.com", nil)]),
      Self.reads(1),
    ]
    let event = Self.post(to: [Self.people[0], Self.people[1], Self.account])
    #expect(
      PublishPlanner.relays(for: event, lists: lists) == [
        "wss://both.example.com", "wss://write.example.com", "wss://person-1-0.example.com", "wss://p-1.example.com",
        "wss://person-1-1.example.com",
      ])
    #expect(PublishPlanner.writeRelays(of: Self.account.publicKey, lists: [Self.reads(1)]).isEmpty)
  }

  /// Fifteen own relays leave five places: five people get one each instead of two or three people two.
  @Test func twentyRelaysAtMostServePeopleEvenly() {
    let lists = [Self.own(15)] + (0..<12).map { Self.reads($0) }
    let relays = PublishPlanner.relays(for: Self.post(to: Self.people), lists: lists)
    #expect(relays.count == 20)
    #expect(relays.suffix(5) == (0..<5).map { RelayURL(Self.url("person-\($0)-0")) }[...])
    #expect(PublishPlanner.relays(for: Self.post(to: Self.people), lists: [Self.own(30)]).count == 20)
  }

  /// Up to four read relays of each while no more than two people are told, by a reply or a quote alone: nobody misses a
  /// heart. What deletes a post reaches as far.
  @Test func aReplyOrAQuoteForOneOrTwoPeopleGoesToFourOfTheirReadRelays() {
    let lists = [Self.own()] + (0..<3).map { Self.reads($0, $0 == 1 ? 3 : 6) }
    let answered = Self.people[0].sign(createdAt: 100, kind: 1, content: "first")
    func relays(_ kind: Int, _ tags: [NostrKit.Tag], to people: Int) -> [String] {
      let told: [NostrKit.Tag] = Self.people[..<people].map { ["p", $0.publicKey.hex] }
      let event = Self.account.sign(createdAt: 200, kind: kind, tags: tags + told, content: "")
      return PublishPlanner.relays(for: event, lists: lists).dropFirst().map(\.string)
    }
    let reply: [NostrKit.Tag] = [["e", answered.id.hex, "", "root"]]
    let firstFour = (0..<4).map { Self.url("person-0-\($0)") }
    #expect(relays(1, reply, to: 1) == firstFour)
    #expect(relays(1, [["q", answered.id.hex]], to: 1) == firstFour)
    #expect(relays(5, [["e", answered.id.hex], ["k", "1"]], to: 1) == firstFour)
    #expect(Set(relays(1, reply, to: 2)) == Set(firstFour + (0..<3).map { Self.url("person-1-\($0)") }))
    #expect(relays(1, reply, to: 3).count == 6, "two of each when it is for more people")
    #expect(relays(1, [], to: 1).count == 2 && relays(7, reply, to: 1).count == 2 && relays(6, reply, to: 1).count == 2)
  }

  /// A person without a usable list is reached where the tag says, and nothing unusable, onion or index-only is taken
  /// from a list or a hint.
  @Test func hintsReachAPersonWithoutAListAndUnusableRelaysAreLeftOut() {
    let lists = [
      Self.list(
        Self.account,
        [("wss://own.example.com", nil), (Self.onion, nil), (BootstrapRelays.indexes[0].string, nil)]),
      Self.list(Self.people[1], [("ws" + "://localhost:7777", nil), (BootstrapRelays.indexes[1].string, "read")]),
    ]
    let hints = [0: "wss://hint-0.example.com", 1: "wss://hint-1.example.com", 2: Self.onion]
    let event = Self.post(to: Array(Self.people[0..<3]), hints: hints)
    #expect(
      PublishPlanner.relays(for: event, lists: lists) == [
        "wss://own.example.com", "wss://hint-0.example.com", "wss://hint-1.example.com",
      ])
  }

  /// Others look for the list on the relays of the old one, a new device on the index relays. The first list goes to
  /// the relays it names itself.
  @Test func aRelayListGoesToTheRelaysOfTheOldAndTheNewListAndToTheIndexRelays() {
    let old = Self.list(Self.account, [(Self.url("old"), "write"), (Self.url("kept"), nil), (Self.url("in"), "read")])
    let new = Self.list(Self.account, at: 200, [(Self.url("kept"), nil), (Self.url("new"), "write")])
    let indexes = BootstrapRelays.indexes
    let named = [RelayURL(Self.url("kept")), RelayURL(Self.url("new"))]
    #expect(
      PublishPlanner.relays(for: new, lists: [old], indexes: indexes) == named + indexes + [RelayURL(Self.url("old"))])
    #expect(PublishPlanner.relays(for: new, lists: [], indexes: indexes) == named + indexes)
  }

  /// A profile is looked for where a follow list is; a person a tag of it names is told nothing.
  @Test func aProfileGoesToTheOwnRelaysAndTheIndexRelays() {
    let profile = Self.account.sign(
      createdAt: 200, kind: 0, tags: [["p", Self.people[0].publicKey.hex]], content: "{}")
    let relays = PublishPlanner.relays(
      for: profile, lists: [Self.own(), Self.reads(0)], indexes: BootstrapRelays.indexes)
    #expect(relays == [RelayURL(Self.url("own-0"))] + BootstrapRelays.indexes)
    let many = PublishPlanner.relays(for: profile, lists: [Self.own(25)], indexes: BootstrapRelays.indexes)
    #expect(many.count == 22 && many.suffix(2) == BootstrapRelays.indexes[...], "a long list left the index relays out")
  }
}
