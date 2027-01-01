import Compose
import DirectMessages
import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SwiftUI
import Testing
import UIKit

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

  /// A message's sheet opens with what the relays have: its text is there for a tap, and not before.
  @Test(.hangCap) func aMessagesTextIsCoveredUntilATap() async throws {
    let world = try MessagesHarness()
    try world.keep([try await world.wrap("a secret word", from: world.alice, sent: 60)])
    let run = await world.running(try await world.launch())
    defer { run.cancel() }
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    let model = ConversationModel(conversation, messages: world.model)
    await model.read()
    let message = try #require(model.shown.first)
    let decrypted = try await world.model.box?.decryptedEvent(of: message.id, in: conversation)
    #expect(decrypted?.contains("a secret word") == true)

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    // All of it is on the screen: a list makes no rows further down.
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 3_000)
    window.rootViewController = UIHostingController(rootView: MessageEventView(message: message, model: model))
    window.isHidden = false
    defer { window.isHidden = true }
    await eventually { Self.texts(in: window).contains { $0.contains(#""kind": 1059"#) } }
    // Longer than it takes to open the message and to show it.
    try await Task.sleep(for: .seconds(1))
    window.layoutIfNeeded()
    #expect(Self.texts(in: window).allSatisfy { !$0.contains("secret") })
  }

  private static func texts(in view: UIView) -> [String] {
    [(view as? UITextView)?.text].compactMap(\.self) + view.subviews.flatMap { texts(in: $0) }
  }
}
