import AstrenzaDesign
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

  static func activity(
    _ second: Int64, kind: Int, of post: Event, _ content: String = "", by author: PublicKey = alice
  ) -> Event {
    Fix.event(
      author, second, kind: kind, tags: [["e", post.id.hex], ["p", me.hex], ["emoji", "wave", wave]], content: content)
  }

  static func list(
    _ entries: [Event], context: [Event] = [], grouping: HomeActivityGrouping = .adjacent
  ) -> HomeMaterializer {
    var list = HomeMaterializer(authors: nil, activityAccount: me, grouping: grouping)
    _ = list.start(entries, context: context, cut: false)
    return list
  }

  nonisolated static let displays: [Display] = [
    Display(.large), Display(.large, RowLook(density: .compact, pictures: .small)),
    Display(.xxxLarge, RowLook(density: .roomy, pictures: .medium)),
    Display(.accessibility3, RowLook(density: .compact, pictures: .medium)), Display(.accessibility5),
  ]

  /// What the user chose under "Display".
  struct Display {
    let size: DynamicTypeSize
    let look: RowLook

    init(_ size: DynamicTypeSize, _ look: RowLook = RowLook()) { (self.size, self.look) = (size, look) }
  }

  /// A row has its height from its first frame on, for somebody alone and for several, whatever they did and whatever
  /// arrives: names, pictures, another person beside several. Only what its card draws changes it, which is declared.
  @Test(arguments: displays, HomeResolverLayoutTests.widths)
  func anActivityRowKeepsItsHeightOrDeclaresTheChange(chosen: Display, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let display = ResolverDisplay.shared
    let post = Fix.event(Self.me, 12, content: "my post https://media.example.com/a.jpg")
    let long = String(repeating: "A long name :wave: ", count: 30)
    let people = (2..<16).map { Fix.key($0) }
    let profiles = people.enumerated().map { number, person in
      Fix.event(
        person, 20, kind: 0, tags: [["emoji", "wave", Self.wave]],
        content: #"{"name":"\#(number == 0 ? long : "Example \(number)")","picture":"\#(Self.avatar)"}"#)
    }
    let pictures = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    pictures.keep(HomeResolverLayoutTests.picture(width: 3000, height: 20), for: Self.wave, .emoji)
    pictures.keep(HomeResolverLayoutTests.picture(width: 40, height: 2000), for: Self.avatar, .avatar)
    let used = ["+", ":wave:", "🔥", "🎉", "👀", "🚀", "😂", "🙏", "🌊", "🍀", "+", "+", "+", "+"]
    func rows(_ count: Int) -> [[Event]] {
      let reactions = (0..<count).map {
        Self.activity(200 - Int64($0), kind: 7, of: post, used[$0], by: people[$0])
      }
      return [reactions, (0..<count).map { Self.activity(200 - Int64($0), kind: 6, of: post, by: people[$0]) }]
    }
    var heights: [HomeRowLayout: [String: CGFloat]] = [:]
    for entries in [1, 2, 5, 14].flatMap(rows) {
      func measure(_ state: String, _ apply: (inout HomeMaterializer) -> Void) throws {
        var list = Self.list(entries)
        apply(&list)
        let drawn = try #require(list.post(entries[0].id))
        try #require(drawn.people.count == min(entries.count, 10) && drawn.crowd?.count == entries.count)
        heights[HomeTimelineSource.layout(of: drawn), default: [:]]["\(state), \(entries.count), \(entries[0].kind)"] =
          HomeResolverLayoutTests.height(drawn, width: width, size: chosen.size, look: chosen.look)
      }
      display.images = nil
      try measure("first") { _ in }
      try measure("not found") { _ = $0.notesEnded(notFound: [.id(post.id)], failed: []) }
      try measure("profiles") { _ = $0.ingest([], context: profiles) }
      try measure("post") { _ = $0.ingest([], context: [post]) }
      display.images = pictures
      try measure("all") {
        _ = $0.ingest([], context: [post] + profiles)
        _ = $0.apply([.image(Self.wave, .emoji), .image(Self.avatar, .avatar)])
      }
      display.mobileData = true
      display.images = nil
      try measure("mobile data") { _ = $0.ingest([], context: [post] + profiles) }
      display.mobileData = false
    }
    // Somebody alone or several, with the post or without it.
    #expect(heights.count == 4)
    for (layout, measured) in heights {
      #expect(Set(measured.values).count == 1, "width \(width), \(chosen), \(layout): \(measured)")
    }
  }

  /// The spacing and the picture size chosen under "Display" count here as in a post: around the row, above the sentence
  /// of several, above the card, and for the picture in it.
  @Test(arguments: [1, 2]) func theChosenLookCountsInARow(people: Int) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let url = "https://media.example.com/a.jpg"
    let post = Fix.event(Self.me, 12, tags: [["imeta", "url \(url)", "dim 1600x800"]], content: "my post \(url)")
    let entries = (0..<people).map { Self.activity(200 - Int64($0), kind: 7, of: post, "+", by: Fix.key(2 + $0)) }
    let drawn = try #require(Self.list(entries, context: [post]).post(entries[0].id))
    func height(_ look: RowLook) -> CGFloat {
      HomeResolverLayoutTests.height(drawn, width: 402, size: .large, look: look)
    }
    let normal = height(RowLook())
    let sentence: CGFloat = people > 1 ? 3 : 0
    #expect(abs(height(RowLook(density: .compact)) - (normal - 2 * 4 - 3 - sentence)) < 0.5)
    #expect(abs(height(RowLook(density: .roomy)) - (normal + 2 * 6 + 3 + sentence)) < 0.5)
    // The picture is as wide as the card without its padding and half as high, then half of that.
    #expect(abs(height(RowLook(pictures: .small)) - (normal - (402 - 32 - 20) / 4)) < 0.5)
  }

  /// The sentence names the newest, counts the others, and has every emoji once; only likes are called so.
  @Test func theSentenceSaysWhoDidWhat() throws {
    let post = Fix.event(Self.me, 10, content: "hello there")
    func said(_ entries: [Event]) throws -> String {
      let drawn = try #require(Self.list(entries, grouping: .byPost).post(entries[0].id))
      let sentence = HomeActivitySentence(drawn, try #require(drawn.activity))
      let emoji = sentence.emoji.map(\.content).joined()
      return "\(sentence.beforeName)N\(sentence.afterName)\(emoji)\(sentence.afterEmoji)"
    }
    func did(_ kind: Int, _ contents: String...) -> [Event] {
      contents.enumerated().map {
        Self.activity(100 - Int64($0), kind: kind, of: post, $1, by: Fix.key(2 + $0))
      }
    }
    #expect(try said(did(7, "+")) == "N liked")
    #expect(try said(did(7, "+", "❤️")) == "N and 1 other liked")
    #expect(try said(did(7, "🔥")) == "N reacted 🔥")
    #expect(try said(did(7, "🔥", "+", ":wave:", "🔥")) == "N and 3 others reacted 🔥+:wave:")
    #expect(try said(did(6, "")) == "N reposted")
    #expect(try said(did(6, "", "", "")) == "N and 2 others reposted")
    // By post, where both are in one row.
    let repost = Self.activity(50, kind: 6, of: post, by: Self.alice)
    #expect(try said(did(7, "+") + [repost]) == "N liked and reposted")
    #expect(try said(did(7, "+", "+") + [repost]) == "N and 1 other liked and reposted")
    #expect(try said(did(7, "🔥") + [repost]) == "N reacted 🔥 and reposted")
    #expect(try said(did(7, "🔥", "+") + [repost]) == "N and 1 other reacted 🔥+ and reposted")
  }

  /// Where the line is too short for the sentence, the name is cut and nothing after it: in Japanese the verb comes last.
  @Test(arguments: [390, 375] as [CGFloat])
  func aShortLineCutsTheNameAndNotTheWords(width: CGFloat) throws {
    let post = Fix.event(Self.me, 10, content: "hello there")
    let entries = ["🎉", "🐈", "🎉"].enumerated().map {
      Self.activity(100 - Int64($0), kind: 7, of: post, $1, by: Fix.key(2 + $0))
    }
    let profile = Fix.profile(Self.alice, 20, name: "Example Person 133")
    let drawn = try #require(Self.list(entries, context: [post, profile]).post(entries[0].id))
    let sentence = HomeActivitySentence(
      beforeName: "", afterName: "さん ほか2人が ", afterEmoji: " でリアクション",
      emoji: drawn.signs.compactMap(\.activity?.emoji))
    let line = HomeActivitySentenceText(post: drawn, sentence: sentence).frame(width: width - 32)
    let (before, after) = (Text(verbatim: sentence.afterName), Text(verbatim: sentence.afterEmoji))
    let words = Text("\(before.foregroundStyle(.textSecondary))🎉🐈\(after.foregroundStyle(.textSecondary))")
    #expect(try Self.ends(line, with: words.font(.subheadline).fixedSize()))
  }

  /// Whether the last that `line` draws is all that `end` draws.
  static func ends(_ line: some View, with end: some View) throws -> Bool {
    let whole = try ink(end)
    let last = try ink(line, columns: whole.count)
    return whole.count == last.count && whole[0].count == last[0].count
      && zip(whole.joined(), last.joined()).allSatisfy { abs(Int($0) - Int($1)) < 16 }
  }

  /// How strongly a view draws, column by column, without the empty room around it; only its last columns where their
  /// number is given.
  private static func ink(_ view: some View, columns: Int? = nil) throws -> [[UInt8]] {
    let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, .large))
    renderer.scale = 3
    let image = try #require(renderer.cgImage)
    let (width, height) = (image.width, image.height)
    var pixels = [UInt8](repeating: 0, count: width * height)
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    func trimmed(_ lines: [[UInt8]]) throws -> ArraySlice<[UInt8]> {
      let isDrawn = { (line: [UInt8]) in line.contains { $0 > 0 } }
      return lines[try #require(lines.firstIndex(where: isDrawn))...(try #require(lines.lastIndex(where: isDrawn)))]
    }
    let drawn = try trimmed((0..<width).map { x in (0..<height).map { pixels[$0 * width + x] } })
      .suffix(columns ?? width)
    let rows = try trimmed((0..<height).map { y in drawn.map { $0[y] } })
    return drawn.indices.map { x in rows.map { $0[x - drawn.startIndex] } }
  }

  @Test func voiceOverSaysWhoDidWhat() throws {
    let post = Fix.event(Self.me, 10, content: "hello there")
    let profile = Fix.profile(Self.alice, 20, name: "Example Author")
    func spoken(_ entries: Event...) throws -> String {
      let drawn = try #require(Self.list(entries, context: [post, profile]).post(entries[0].id))
      return HomeActivityRow.spoken(drawn, try #require(drawn.activity))
    }
    let bob = Fix.key(3)
    #expect(try spoken(Self.activity(100, kind: 7, of: post, "+")) == "Example Author liked your post")
    #expect(
      try spoken(Self.activity(100, kind: 7, of: post, ":wave:")) == "Example Author reacted with wave to your post")
    #expect(
      try spoken(Self.activity(100, kind: 7, of: post, "🔥"), Self.activity(99, kind: 7, of: post, "+", by: bob))
        == "Example Author and 1 other reacted with 🔥 and heart to your post")
    #expect(try spoken(Self.activity(100, kind: 6, of: post)) == "Example Author reposted your post")
    #expect(
      try spoken(Self.activity(100, kind: 6, of: post), Self.activity(99, kind: 6, of: post, by: bob))
        == "Example Author and 1 other reposted your post")
  }

  /// What comes in above the entry being read leaves it where it is: a new entry, and somebody who joins the row at the
  /// top, which grows by a line.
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
      Self.activity(2_000, kind: 7, of: mine, "🔥", by: Fix.key(3)),
      Fix.event(Self.alice, 2_001, tags: [["p", Self.me.hex]], content: "a new reply"),
    ]
    source.receive(new, context: [])
    sim.idle(3)
    #expect(source.rowIDs.prefix(2) == [HomeTimelineSource.rowID(new[1].id), HomeTimelineSource.rowID(entries[0].id)])
    #expect(source.post(source.rowIDs[1])?.crowd?.count == 2)
    for (row, offset) in before {
      let moved = try #require(sim.offset(of: row)) - (offset ?? 0)
      #expect(abs(moved) <= ContainerSimulation.threshold, "\(row.rawValue) moved \(moved) pt")
    }
  }
}
