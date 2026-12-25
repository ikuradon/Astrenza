import Foundation
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The JSON of "Show event" (docs/spec.md, "Show event").
@MainActor
struct EventJSONTests {
  /// The fields keep their order and the texts their escapes; what is copied is what came, to the byte.
  @Test func anEventIsSetInLinesAndCopiedAsItCame() {
    let raw = #"{"kind":1, "tags":[["e","ab"],["t","x"]],"content":"a \"b\", {c}\u00e9","x":[],"n":1.50,"id":"00"}"#
    let json = EventJSON(raw)
    #expect(
      json.pieces == [
        #"""
        {
          "kind": 1,
          "tags": [
            ["e", "ab"],
            ["t", "x"]
          ],
          "content": "a \"b\", {c}\u00e9",
          "x": [],
          "n": 1.50,
          "id": "00"
        }
        """#
      ])
    #expect(json.raw == raw && !json.isCut)
  }

  /// A huge one shows its start, never half a character, and is still copied whole.
  @Test func aHugeEventIsCutToBeShownOnly() {
    let raw = #"{"content":""# + String(repeating: "あ", count: 40_000) + #""}"#
    let json = EventJSON(raw)
    #expect(json.isCut && json.raw == raw)
    let shown = json.pieces.joined()
    #expect(shown.utf8.count <= EventJSON.limit + 100 && !shown.contains("\u{FFFD}") && shown.hasSuffix("あ"))
    // Nothing but brackets: neither a long wait nor a page of spaces.
    let nested = EventJSON(String(repeating: "[", count: 200_000))
    #expect(nested.pieces.joined().utf8.count < 2 * EventJSON.limit)
  }

  /// A sign that turns the direction of what follows is written out: it would show the fields in another order.
  @Test func signsThatTurnTheTextAreWrittenOut() {
    let json = EventJSON("{\"content\":\"a\u{202E}b\"}")
    #expect(json.pieces.joined().contains(#""a\u202eb""#) && json.raw.contains("\u{202E}"))
  }

  /// A repost's sheet has the repost and its post, a person's their profile and their lists.
  @Test func theSheetReadsWhatTheRowIsMadeOf() throws {
    let (alice, bob) = (HomeFixtures.key(1), HomeFixtures.key(2))
    let post = HomeFixtures.event(alice, 100, content: "hello")
    let repost = HomeFixtures.event(bob, 200, kind: 6, tags: [["e", post.id.hex]])
    let profiles = [
      HomeFixtures.event(alice, 90, kind: 0, content: "{}"), HomeFixtures.event(alice, 80, kind: 10_002),
    ]
    let store = FixtureEventStore([post, repost] + profiles)
    #expect(try EventRequest.post(post.id, row: post.id).events(in: store).map(\.id) == [post.id])
    #expect(try EventRequest.post(post.id, row: repost.id).events(in: store).map(\.kind) == [6, 1])
    #expect(try EventRequest.person(alice).events(in: store).map(\.kind) == [0, 10_002])
    #expect(try EventRequest.person(bob).events(in: store).isEmpty)
    let shown = try #require(try EventRequest.post(post.id, row: post.id).events(in: store).first)
    #expect(shown.json.raw == post.rawJSONString && !shown.relays.isEmpty)
  }
}
