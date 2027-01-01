import HTTPFetch
import HomeTimeline
import NostrKit
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The lines above a reply's text say whom and what it answers. Nearly all of it comes late, so a real row has one
/// height whatever they say.
@MainActor @Suite(.serialized)
struct ReplyingToLayoutTests {
  typealias Fix = HomeFixtures
  private static let writer = Fix.key(1)
  private static let answered = Fix.key(2)

  private static func parent(_ content: String, kind: Int = 1, tags: [NostrKit.Tag] = []) -> Event {
    Fix.event(answered, 50, kind: kind, tags: tags, content: content)
  }

  /// What a post answered can be, stored.
  private static let parents: [(name: String, event: Event)] = [
    ("words", parent(String(repeating: "Many words\nof the post answered ", count: 30))),
    ("emoji", parent(":wave: hello :wave:", tags: [["emoji", "wave", HomeResolverLayoutTests.wave]])),
    ("picture", parent("https://media.example.com/0.jpg")),
    ("quote", parent("", tags: [["q", Fix.event(answered, 40).id.hex]])),
    ("covered", parent("hidden", tags: [["content-warning", "a reason"]])),
    ("an article", parent("text", kind: 30_023, tags: [["d", "a"], ["title", "A title"]])),
    ("another kind", parent("a poll", kind: 1068)),
  ]

  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aReplysRowIsAsHighWhateverIsKnownOfWhatItAnswers(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    ResolverDisplay.shared.images = HomeResolverLayoutTests.display()
    let name = Fix.event(
      Self.answered, 10, kind: 0, content: #"{"name":"\#(String(repeating: "A long name ", count: 9))"}"#)
    var heights: [String: CGFloat] = [:]
    for (label, parent) in Self.parents {
      let reply = Fix.event(Self.writer, 100, tags: [["e", parent.id.hex, "", "reply"]], content: "yes")
      var home = HomeMaterializer(authors: [Self.writer])
      func measure(_ state: String) throws {
        let post = try #require(home.post(reply.id))
        heights["\(label), \(state)"] = HomeResolverLayoutTests.height(post, width: width, size: size)
      }
      _ = home.start([reply], cut: false)
      try measure("loading")
      _ = home.notesEnded(notFound: [.id(parent.id)], failed: [])
      try measure("not found")
      _ = home.notesEnded(notFound: [], failed: [.id(parent.id)])
      try measure("failed")
      _ = home.ingest([parent, name])
      try measure("stored")
      #expect(home.post(reply.id)?.answered?.name != nil)
      _ = home.judged([parent.id], among: [parent.id]) { _ in nil }
      try measure("muted")
      _ = home.ingest([Fix.deletion(Self.answered, 60, of: [parent.id])])
      try measure("deleted")
    }
    #expect(Set(heights.values).count == 1, "\(heights)")
    let post = Fix.event(Self.writer, 100, content: "yes")
    var home = HomeMaterializer(authors: [Self.writer])
    _ = home.start([post], cut: false)
    let plain = HomeResolverLayoutTests.height(try #require(home.post(post.id)), width: width, size: size)
    #expect(heights.values.allSatisfy { $0 > plain })
  }

  /// "My relays only" asks nobody else, and the line says so of a post that was not found.
  @Test func aPostNotFoundOnTheAccountsOwnRelaysIsSaidToBeMissingThere() {
    let display = ResolverDisplay.shared
    let saved = display.ownRelaysOnly
    defer { display.ownRelaysOnly = saved }
    let line = ReplyingToLine(answered: nil)
    let missing = HomeCardNote(id: Self.parent("not stored").id, state: .notFound)
    display.ownRelaysOnly = false
    #expect(line.said(missing) == Text("This post could not be found"))
    display.ownRelaysOnly = true
    #expect(line.said(missing) == Text("Not found on your relays"))
  }
}
