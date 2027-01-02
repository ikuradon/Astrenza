import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import Compose

/// A list of people is replaced as a whole (docs/spec.md, "Lists"): whatever else is in it stays.
struct PeopleListDraftsTests {
  private static let me = TestSigner(label: "list-owner")
  private static let people = (0..<3).map { TestSigner(label: "list-person-\($0)").publicKey }
  private static let tags: [NostrKit.Tag] = [
    ["d", "friends"], ["name", "Friends"], ["p", people[0].hex, "wss://relay.example.com", "Ann"],
    ["image", "https://example.com/friends.png"], ["p", people[1].hex],
  ]

  private static func list(at time: Int64 = 100, _ tags: [NostrKit.Tag] = tags) -> Event {
    me.sign(createdAt: time, kind: 30_000, tags: tags, content: "sealed")
  }

  @Test func onePersonMoreOrLessKeepsTheRest() throws {
    let more = try #require(EventDraft.peopleList(Self.list(), with: Self.people[2], true, createdAt: 50))
    #expect(more.kind == 30_000 && more.content == "sealed" && more.createdAt == 101)
    #expect(more.tags == Self.tags + [["p", Self.people[2].hex]])
    let less = try #require(EventDraft.peopleList(Self.list(), with: Self.people[0], false, createdAt: 200))
    #expect(less.tags == Self.tags.filter { $0.value != Self.people[0].hex } && less.content == "sealed")
    #expect(EventDraft.peopleList(Self.list(), with: Self.people[1], true, createdAt: 200) == nil)
    #expect(EventDraft.peopleList(Self.list(), with: Self.people[2], false, createdAt: 200) == nil)
  }

  /// "Undo" of a removal: their tag as another app wrote it, where it stood, also in a list that was changed since.
  @Test func whoeverWasTakenOffIsPutBackAsTheyStoodThere() throws {
    for person in Self.people.prefix(2) {
      let without = try #require(EventDraft.peopleList(Self.list(), with: person, false, createdAt: 200))
      let taken = try #require(TakenOffList(person, in: Self.list()))
      let back = EventDraft.peopleList(Self.list(at: 200, without.tags), puttingBack: taken, createdAt: 150)
      #expect(back?.tags == Self.tags && back?.content == "sealed" && back?.createdAt == 201)
    }
    let taken = try #require(TakenOffList(Self.people[0], in: Self.list()))
    let changed: [NostrKit.Tag] = [["d", "friends"], ["p", Self.people[1].hex], ["p", Self.people[2].hex]]
    let back = EventDraft.peopleList(Self.list(at: 300, changed), puttingBack: taken, createdAt: 400)
    #expect(back?.tags == [changed[0], Self.tags[2]] + changed[1...])
    // The other phone put them back already.
    #expect(EventDraft.peopleList(Self.list(), puttingBack: taken, createdAt: 400) == nil)
    #expect(TakenOffList(Self.people[2], in: Self.list()) == nil)
  }

  /// `name` is what older apps wrote: both say the same afterwards.
  @Test func anotherNameKeepsTheRest() throws {
    let renamed = try #require(EventDraft.peopleList(Self.list(), titled: "Close friends", createdAt: 200))
    #expect(renamed.tags.filter { !["name", "title"].contains($0.name) } == Self.tags.filter { $0.name != "name" })
    let list = try #require(PeopleList(event: Self.list(at: 200, renamed.tags)))
    #expect(list.title == "Close friends" && list.people == Array(Self.people.prefix(2)) && list.hasPrivatePart)
    #expect(EventDraft.peopleList(Self.list(), titled: "Friends", createdAt: 200) == nil)
  }

  /// Those on it were not told, so the deletion names nobody.
  @Test func aDeletionNamesTheListAlone() {
    let list = Self.list()
    let deletion = EventDraft.deletion(ofPeopleList: list, createdAt: 200)
    #expect(
      deletion.tags == [["e", list.id.hex], ["a", "30000:\(Self.me.publicKey.hex):friends"], ["k", "30000"]])
  }
}
