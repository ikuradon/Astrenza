import CoreGraphics
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The rows of reactions and reposts on the screen (docs/spec.md, "Mentions").
@MainActor @Suite(.serialized)
struct MentionsLayoutTests {
  typealias Fix = HomeFixtures
  static let me = Fix.key(1)
  static let alice = Fix.key(2)
  static let wave = "https://img.example.com/wave.png"
  static let avatar = "https://img.example.com/avatar.png"

  static func activity(_ second: Int64, kind: Int, of post: Event, _ content: String = "") -> Event {
    Fix.event(
      alice, second, kind: kind, tags: [["e", post.id.hex], ["p", me.hex], ["emoji", "wave", wave]], content: content)
  }

  static func list(_ entries: [Event], context: [Event] = []) -> HomeMaterializer {
    var list = HomeMaterializer(authors: nil, activityAccount: me)
    _ = list.start(entries, context: context, cut: false)
    return list
  }

  /// A row has one height from its first frame on, whoever did what with whichever post, and whatever arrives: the
  /// profile, the pictures, the post, or that there is none.
  @Test(
    arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5],
    HomeResolverLayoutTests.widths)
  func anActivityRowHasOneHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let display = ResolverDisplay.shared
    let posts = [
      Fix.event(Self.me, 10, content: "hi"),
      Fix.event(
        Self.me, 11, tags: [["emoji", "wave", Self.wave]],
        content: (0..<30).map { "A long line \($0) :wave:" }.joined(separator: "\n")),
      Fix.event(Self.me, 12, content: "https://media.example.com/a.jpg"),
      Fix.event(Self.me, 13, tags: [["content-warning", "spoiler"]], content: "covered"),
    ]
    let long = String(repeating: "A long name :wave: ", count: 30)
    let profile = Fix.event(
      Self.alice, 20, kind: 0, tags: [["emoji", "wave", Self.wave]],
      content: #"{"name":"\#(long)","picture":"\#(Self.avatar)"}"#)
    let pictures = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    pictures.keep(HomeResolverLayoutTests.picture(width: 3000, height: 20), for: Self.wave, .emoji)
    pictures.keep(HomeResolverLayoutTests.picture(width: 40, height: 2000), for: Self.avatar, .avatar)
    var heights: [String: CGFloat] = [:]
    for (index, post) in posts.enumerated() {
      let entries = [
        Self.activity(100, kind: 7, of: post, "+"), Self.activity(101, kind: 7, of: post, ":wave:"),
        Self.activity(102, kind: 7, of: post, "🔥"), Self.activity(103, kind: 6, of: post),
      ]
      for entry in entries {
        func measure(_ state: String, _ apply: (inout HomeMaterializer) -> Void) throws {
          var list = Self.list([entry])
          apply(&list)
          let drawn = try #require(list.post(entry.id))
          try #require(drawn.activity != nil)
          heights["\(state), post \(index), \(entry.createdAt)"] = HomeResolverLayoutTests.height(
            drawn, width: width, size: size)
        }
        display.images = nil
        try measure("first") { _ in }
        try measure("not found") { _ = $0.notesEnded(notFound: [post.id], failed: []) }
        try measure("post") { _ = $0.ingest([post]) }
        display.images = pictures
        try measure("all") {
          _ = $0.ingest([post, profile])
          _ = $0.apply([.image(Self.wave, .emoji), .image(Self.avatar, .avatar)])
        }
        display.mobileData = true
        try measure("mobile data") { _ = $0.notesEnded(notFound: [], failed: [post.id]) }
        display.mobileData = false
      }
    }
    #expect(Set(heights.values).count == 1, "width \(width), \(size): \(heights.sorted { $0.key < $1.key })")
  }

  @Test func voiceOverSaysWhoDidWhatToWhichPost() throws {
    let post = Fix.event(Self.me, 10, content: "hello there")
    let profile = Fix.profile(Self.alice, 20, name: "Example Author")
    func spoken(_ entry: Event, _ context: [Event]) throws -> String {
      let drawn = try #require(Self.list([entry], context: context).post(entry.id))
      return HomeActivityRow.spoken(drawn, try #require(drawn.activity))
    }
    let fire = Self.activity(100, kind: 7, of: post, "🔥")
    #expect(try spoken(fire, [post, profile]) == "Example Author reacted with 🔥 to your post: hello there")
    #expect(try spoken(fire, [profile]) == "Example Author reacted with 🔥 to your post")
    #expect(
      try spoken(Self.activity(100, kind: 7, of: post, ":wave:"), [post, profile])
        == "Example Author reacted with wave to your post: hello there")
    #expect(
      try spoken(Self.activity(100, kind: 6, of: post), [post, profile])
        == "Example Author reposted your post: hello there")
  }

  /// New entries go in above the one being read, reactions and posts alike, and it stays where it is.
  @Test func aNewEntryAboveMovesNothingBeingRead() async throws {
    let mine = Fix.event(Self.me, 10, content: "my post")
    let entries = (0..<30).map { index in
      let second = 1_000 - Int64(index)
      return index % 2 == 0
        ? Self.activity(second, kind: 7, of: mine, "+")
        : Fix.event(Self.alice, second, tags: [["p", Self.me.hex]], content: "a reply\nof \(second)")
    }
    let source = HomeTimelineSource(mentionsOf: Self.me, host: .display())
    source.start(entries, context: [mine], cut: false)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    sim.beginSetup("scroll")
    for _ in 0..<10 { sim.step(scroll: 60) }
    sim.idle(2)
    let before = sim.visibleRows().map { ($0.rowID, sim.offset(of: $0.rowID)) }
    try #require(before.count > 2)

    sim.begin("new entries", moving: false)
    let new = [
      Self.activity(2_000, kind: 7, of: mine, "🔥"),
      Fix.event(Self.alice, 2_001, tags: [["p", Self.me.hex]], content: "a new reply"),
    ]
    source.receive(new, context: [])
    sim.idle(3)
    #expect(source.rowIDs.prefix(2) == [HomeTimelineSource.rowID(new[1].id), HomeTimelineSource.rowID(new[0].id)])
    for (row, offset) in before {
      let moved = try #require(sim.offset(of: row)) - (offset ?? 0)
      #expect(abs(moved) <= ContainerSimulation.threshold, "\(row.rawValue) moved \(moved) pt")
    }
  }
}
