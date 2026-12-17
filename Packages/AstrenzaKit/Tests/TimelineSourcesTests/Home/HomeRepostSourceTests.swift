import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Reposts": a repost draws its stored target as a full post, quote card included, under a strip.
@MainActor @Suite(.hangCap)
struct HomeRepostSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let carol = Fix.key(3)
  let dave = Fix.key(4)

  /// The lookup of the note a repost's target quotes goes with that card's hints, as a quote card's does.
  @Test func theHintsOfTheTargetsQuoteCardGoWithItsLookup() throws {
    let quoted = Fix.event(dave, 20)
    let target = Fix.event(carol, 50, tags: [["q", quoted.id.hex, "wss://hint.example.com", dave.hex]], content: "q")
    let shared = Fix.event(alice, 100, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    var home = HomeMaterializer(authors: [alice])
    _ = home.start([shared], context: [target], cut: false)
    let post = try #require(home.post(shared.id))
    let hints = HomeTimelineSource.noteHints(of: [post])
    #expect(Array(hints.keys) == [quoted.id])
    #expect(hints[quoted.id]?.author == dave)
    #expect(hints[quoted.id]?.referencing == [target.id])
  }
}
