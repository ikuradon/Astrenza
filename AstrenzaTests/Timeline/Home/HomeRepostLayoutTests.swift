import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The layout of a repost row (decision 0002, "Reposts"; plan 4.5 a), measured on the real row at the widths of an
/// iPhone SE (3rd generation), an iPhone 17 Pro and the narrowest width, at the default and a large Dynamic Type size:
/// the strip has one height whatever the reposter's name or profile and the repost's time; the placeholder has one
/// height in every state that draws no note; and the note a repost draws is the note's own row under the strip, so the
/// strip and its space add the same height to every note. The test compares heights measured on the same machine, so
/// it holds whatever the text layout of the OS.
@MainActor @Suite(.serialized)
struct HomeRepostLayoutTests {
  static let reposter = HomeFixtures.key(1)
  static let author = HomeFixtures.key(7)
  static let page = "https://example.com/a-page"
  static let blob = "https://img.example.com/blob.png"

  /// The reposter's profiles: none, a short name, a long name with many emoji and an avatar.
  static var reposterProfiles: [Event?] {
    [
      nil,
      HomeFixtures.event(reposter, 50, kind: 0, content: #"{"name":"R"}"#),
      HomeFixtures.event(
        reposter, 51, kind: 0, tags: [["emoji", "blob", blob]],
        content: #"{"name":"\#(String(repeating: "A long name :blob: ", count: 60))","picture":"\#(blob)"}"#),
    ]
  }

  /// The notes a repost may draw: short and long text, a picture with and without `dim`, a grid, a link, a content
  /// warning, a quote of a note not stored and of a stored one.
  static var targets: [(String, Event)] {
    let media = (0..<3).map { "https://media.example.com/\($0).jpg" }
    let long = (0..<30).map { "A long line \($0) of a reposted note that wraps" }.joined(separator: "\n")
    return [
      ("short", HomeFixtures.event(author, 10, content: "hi")),
      ("long", HomeFixtures.event(author, 11, content: long)),
      (
        "picture with dim",
        HomeFixtures.event(author, 12, tags: [["imeta", "url \(media[0])", "dim 1200x800"]], content: media[0])
      ),
      ("picture without dim", HomeFixtures.event(author, 13, content: "no dim \(media[1])")),
      ("grid", HomeFixtures.event(author, 14, content: "three " + media.joined(separator: " "))),
      ("link", HomeFixtures.event(author, 15, content: "read \(page)")),
      ("content warning", HomeFixtures.event(author, 16, tags: [["content-warning", "spoiler"]], content: "covered")),
      (
        "quote",
        HomeFixtures.event(author, 17, tags: [["q", HomeFixtures.event(author, 5).id.hex]], content: "quoting")
      ),
      ("quote of a stored note", HomeFixtures.event(author, 18, tags: [["q", quotedNote.id.hex]], content: "quoting")),
    ]
  }

  /// The note a target quotes that the store holds: its quote card draws it (a picture, several lines, a quote of its
  /// own).
  static var quotedNote: Event {
    HomeFixtures.event(
      author, 6, tags: [["q", HomeFixtures.event(author, 4).id.hex]],
      content: "a quoted note\nwith\nlines https://media.example.com/2.jpg")
  }

  static func repost(of target: Event, second: Int64 = 100, named: Bool = true) -> Event {
    HomeFixtures.event(
      reposter, second, kind: 6, tags: [["e", target.id.hex]] + (named ? [["p", target.pubkey.hex]] : []))
  }

  static func height(_ post: HomePost, _ width: CGFloat, _ size: DynamicTypeSize) -> CGFloat {
    HomeResolverLayoutTests.height(post, width: width, size: size)
  }

  /// The display as the app has it before anything loaded (no pictures, mobile data mode off); the display as it was.
  static func resetDisplay() -> (ImageCache?, Bool) {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    display.images = nil
    display.mobileData = false
    return saved
  }

  static func restoreDisplay(_ saved: (ImageCache?, Bool)) {
    (ResolverDisplay.shared.images, ResolverDisplay.shared.mobileData) = saved
  }

  /// The note a repost draws is that note's own row under the strip: the repost row is taller than the note's row by
  /// one height, the same for every note and every reposter's profile (the strip has a fixed height).
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aRepostDrawsItsNoteAsTheNotesRowUnderTheStrip(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { Self.restoreDisplay(saved) }
    do {
      var added: Set<CGFloat> = []
      for (name, target) in Self.targets {
        for (index, profile) in Self.reposterProfiles.enumerated() {
          let shared = Self.repost(of: target, second: 100 + Int64(index))
          var home = HomeMaterializer(authors: [Self.reposter, Self.author])
          _ = home.start([target, shared], context: (profile.map { [$0] } ?? []) + [Self.quotedNote], cut: false)
          _ = home.apply([.preview(Self.page, LinkPreview(title: "A title", description: "Words", image: nil))])
          let note = try #require(home.post(target.id))
          let row = try #require(home.post(shared.id))
          #expect(row.repostedPost?.id == target.id, "\(name): the repost draws no note")
          let difference = Self.height(row, width, size) - Self.height(note, width, size)
          #expect(difference > 0, "\(name), profile \(index): \(difference) pt")
          // In pixels (the cache measures at scale 3): two heights of float noise subtract to a hair off a pixel.
          added.insert((difference * 3).rounded())
        }
      }
      #expect(added.count == 1, "width \(width), \(size): the strip added \(added.sorted()) px")
    }
  }

  /// The repost's times: now, minutes, days and decades ago, and the untrusted extremes (the earliest and the latest
  /// a `created_at` can say, the longest texts the time draws).
  static var repostTimes: [Int64] {
    let now = Int64(Date().timeIntervalSince1970)
    return [now, now - 7 * 60, now - 9 * 86_400, 1, 0, -1, Int64.min, Int64.max]
  }

  /// The strip has one height with the repost's time at its end: for every reposter's profile (none, a short name, a
  /// long name with emoji) and every time, the longest at the largest size included, the repost row of one note has one
  /// height, and so has the placeholder's.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func theStripKeepsItsHeightWithTheRepostsTime(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { Self.restoreDisplay(saved) }
    do {
      let note = HomeFixtures.event(Self.author, 10, content: "the note")
      var drawn: [String: CGFloat] = [:]
      var waiting: [String: CGFloat] = [:]
      for (index, profile) in Self.reposterProfiles.enumerated() {
        for time in Self.repostTimes {
          let shared = Self.repost(of: note, second: time)
          var home = HomeMaterializer(authors: [Self.reposter, Self.author])
          _ = home.start([shared], context: profile.map { [$0] } ?? [], cut: false)
          waiting["profile \(index), time \(time)"] = Self.height(try #require(home.post(shared.id)), width, size)
          _ = home.ingest([note])
          let row = try #require(home.post(shared.id))
          #expect(row.repostedPost?.id == note.id, "time \(time): the repost draws no note")
          drawn["profile \(index), time \(time)"] = Self.height(row, width, size)
        }
      }
      #expect(Set(drawn.values).count == 1, "width \(width), \(size): \(drawn.sorted { $0.key < $1.key })")
      #expect(Set(waiting.values).count == 1, "width \(width), \(size): \(waiting.sorted { $0.key < $1.key })")
    }
  }

  /// Every state of a repost that draws no note has the placeholder's one height: loading (with and without the author
  /// the repost names), not found, couldn't load, with mobile data mode's load button, deleted, an unsupported kind;
  /// with every reposter's profile.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func everyPlaceholderStateHasOneHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { Self.restoreDisplay(saved) }
    do {
      let display = ResolverDisplay.shared
      let note = HomeFixtures.event(Self.author, 10, content: "the note")
      let article = HomeFixtures.event(Self.author, 11, kind: 30_023, tags: [["d", "a"]], content: "an article")
      var heights: [String: CGFloat] = [:]
      for (index, profile) in Self.reposterProfiles.enumerated() {
        let context = profile.map { [$0] } ?? []
        func measure(
          _ state: String, _ event: Event, mobileData: Bool = false, _ apply: (inout HomeMaterializer) -> Void
        )
          throws
        {
          var home = HomeMaterializer(authors: [Self.reposter])
          _ = home.start([event], context: context, cut: false)
          apply(&home)
          display.mobileData = mobileData
          defer { display.mobileData = false }
          let row = try #require(home.post(event.id))
          #expect(row.repostedPost == nil, "\(state): a note is drawn")
          #expect(HomeTimelineSource.layout(of: row).repost == .placeholder, "\(state)")
          heights["\(state), profile \(index)"] = Self.height(row, width, size)
        }
        try measure("loading", Self.repost(of: note)) { _ in }
        try measure("loading, no author named", Self.repost(of: note, named: false)) { _ in }
        try measure("not found", Self.repost(of: note)) { _ = $0.notesEnded(notFound: [note.id], failed: []) }
        try measure("failed", Self.repost(of: note)) { _ = $0.notesEnded(notFound: [], failed: [note.id]) }
        try measure("failed in mobile data", Self.repost(of: note), mobileData: true) {
          _ = $0.notesEnded(notFound: [], failed: [note.id])
        }
        try measure("deleted", Self.repost(of: note)) {
          _ = $0.ingest([HomeFixtures.deletion(Self.author, 20, of: [note.id]), note])
        }
        try measure("unsupported", Self.repost(of: article)) { _ = $0.ingest([article]) }
      }
      #expect(Set(heights.values).count == 1, "width \(width), \(size): \(heights.sorted { $0.key < $1.key })")
    }
  }

  /// A note deleted by its author after the repost drew it: the row's layout changes back to the placeholder (declared
  /// by the timeline) and the row has the placeholder's height again.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aNoteDeletedAfterItShowedGoesBackToThePlaceholder(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { Self.restoreDisplay(saved) }
    do {
      let note = HomeFixtures.event(Self.author, 10, content: "the note\nwith\nlines")
      let shared = Self.repost(of: note)
      var home = HomeMaterializer(authors: [Self.reposter])
      _ = home.start([shared], cut: false)
      let loading = try #require(home.post(shared.id))
      _ = home.ingest([note])
      let shown = try #require(home.post(shared.id))
      #expect(Self.height(shown, width, size) > Self.height(loading, width, size))
      #expect(home.ingest([HomeFixtures.deletion(Self.author, 20, of: [note.id])]).resolved == [shared.id])
      let deleted = try #require(home.post(shared.id))
      #expect(HomeTimelineSource.layout(of: shown) != HomeTimelineSource.layout(of: deleted))
      #expect(Self.height(deleted, width, size) == Self.height(loading, width, size))
    }
  }
}
