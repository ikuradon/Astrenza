import NostrKit
import NostrTestSupport
import Testing

@testable import StoreCore

/// The account's own lists of people, as a screen lists them (docs/spec.md, "Lists").
struct PeopleListsTests {
  private static let me = TestSigner(label: "lists-me")

  private static func list(_ name: String, at time: Int64, title: String) -> Event {
    me.sign(createdAt: time, kind: 30_000, tags: [["d", name], ["title", title]], content: "")
  }
  private static func deletion(_ tag: NostrKit.Tag, at time: Int64) -> Event {
    me.sign(createdAt: time, kind: 5, tags: [tag], content: "")
  }

  @Test func theNewestVersionOfEachShowsAndADeletedOneDoesNot() throws {
    let owner = Self.me.publicKey.hex
    let (gone, byID) = (Self.list("gone", at: 100, title: "Gone"), Self.list("id", at: 100, title: "By id"))
    var store = InMemoryStore()
    let events = [
      Self.list("a", at: 100, title: "Old"), Self.list("a", at: 200, title: "New"), gone, byID,
      Self.list("again", at: 300, title: "Made again"), Self.list("mute", at: 100, title: "Muted"),
      Self.deletion(["a", "30000:\(owner):gone"], at: 100), Self.deletion(["e", byID.id.hex], at: 150),
      Self.deletion(["a", "30000:\(owner):again"], at: 299),
    ]
    _ = try store.insert(events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    #expect(Set(try store.peopleLists(of: Self.me.publicKey).map(\.title)) == ["New", "Made again"])
  }
}
