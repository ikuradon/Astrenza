import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// Who did what with a post, from the events a store holds.
struct PostReactionsTests {
  private static let people = (0..<6).map { TestSigner(label: "reactions-\($0)") }
  private let post = people[0].sign(createdAt: 100, kind: 1, content: "the post")
  private let root = people[1].sign(createdAt: 50, kind: 1, content: "the start")

  private func reaction(
    _ person: Int, _ second: Int64, _ content: String = "+", to targets: [Event]? = nil, tags: [NostrKit.Tag] = []
  ) -> Event {
    let named = (targets ?? [post]).map { NostrKit.Tag(["e", $0.id.hex]) }
    return Self.people[person].sign(createdAt: second, kind: 7, tags: named + tags, content: content)
  }

  private func key(_ person: Int) -> PublicKey { Self.people[person].publicKey }

  /// People are counted, not events: one who sent the same twice, or in two forms, counts once.
  @Test func eachPersonCountsOnceForAnEmoji() {
    let reactions = PostReactions(
      to: post.id,
      among: [
        reaction(1, 200, "🎉"), reaction(1, 201, "🎉"), reaction(2, 202, "🎉"),
        reaction(1, 203), reaction(1, 204, "❤️"), reaction(3, 205), reaction(4, 206, "👀"), reaction(5, 207, "-"),
      ])
    #expect(reactions.groups.map(\.emoji.content) == ["+", "🎉", "👀"], "the heart first among equals")
    #expect(reactions.groups.map(\.people) == [[key(3), key(1)], [key(2), key(1)], [key(4)]])
    #expect(reactions.time(of: key(1), reacting: reactions.groups[1].emoji) == 200, "when they did it first")
    #expect(reactions.time(of: key(5), reacting: nil) == nil)
  }

  /// A reaction is to the last post it names; a repost of either kind counts, once for a person.
  @Test func onlyWhatIsAboutThePostCounts() {
    let events = [
      reaction(1, 200, to: [root, post]), reaction(2, 201, to: [post, root]),
      Self.people[3].sign(createdAt: 202, kind: 6, tags: [["e", post.id.hex]], content: ""),
      Self.people[3].sign(createdAt: 203, kind: 16, tags: [["e", post.id.hex]], content: ""),
      Self.people[4].sign(createdAt: 204, kind: 6, tags: [["e", root.id.hex]], content: ""),
      Self.people[5].sign(createdAt: 205, kind: 1, tags: [["e", post.id.hex]], content: "🎉"),
    ]
    let reactions = PostReactions(to: post.id, among: events)
    #expect(reactions.groups.map(\.people) == [[key(1)]])
    #expect(reactions.reposters == [key(3)] && reactions.time(of: key(3), reacting: nil) == 202)
  }

  /// NIP-09: a deletion takes back only what its author sent. Muted people do not count.
  @Test func whatWasTakenBackAndWhoIsMutedDoNotCount() {
    let events = (1...4).map { reaction($0, 200 + Int64($0)) }
    let own = Self.people[1].sign(createdAt: 300, kind: 5, tags: [["e", events[0].id.hex]], content: "")
    let another = Self.people[1].sign(createdAt: 301, kind: 5, tags: [["e", events[1].id.hex]], content: "")
    let reactions = PostReactions(to: post.id, among: events + [own, another], leftOut: [key(3)])
    #expect(reactions.groups.map(\.people) == [[key(4), key(2)]])
  }

  /// Not every app says which set an emoji is from: the first that does is believed, whatever name the picture has there.
  @Test func anEmojiIsFromTheSetAReactionNames() throws {
    let maker = Self.people[5].publicKey.hex
    func cat(_ name: String, _ set: String?) -> NostrKit.Tag {
      NostrKit.Tag(["emoji", name, "https://example.com/cat.png"] + [set].compactMap(\.self))
    }
    let reactions = PostReactions(
      to: post.id,
      among: [
        reaction(1, 200, ":cat:", tags: [cat("cat", nil)]),
        reaction(2, 201, ":cat:", tags: [cat("cat", "30023:\(maker):essay")]),
        reaction(3, 202, ":neko:", tags: [cat("neko", "30030:\(maker):cats")]),
        reaction(4, 203, ":cat:", tags: [cat("cat", "30030:\(maker):others")]), reaction(1, 204),
      ])
    #expect(reactions.groups.map(\.emoji.content) == [":cat:", "+"])
    #expect(reactions.groups.map(\.set?.identifier) == ["cats", nil])
  }
}
