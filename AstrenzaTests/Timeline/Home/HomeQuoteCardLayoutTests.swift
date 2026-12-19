import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The layout of a quote card (decision 0002, "Quote cards"; plan 4.5 a), measured on the real row at the widths of an
/// iPhone SE (3rd generation), an iPhone 17 Pro and the narrowest width, at the default and a large Dynamic Type size:
/// the small card has one height in every state without a note; the cover has one height whatever its reason; the
/// author line one height whatever the author's name, handle or emoji; the text grows to six lines and no further; the
/// media take the normal post's frame at the card's width; the line of the note's own quote adds one fixed height; and
/// two measures agree. The test compares heights measured on the same machine, so it holds whatever the text layout of
/// the OS.
@MainActor @Suite(.serialized)
struct HomeQuoteCardLayoutTests {
  static let poster = HomeFixtures.key(1)
  static let author = HomeFixtures.key(7)
  static let blob = "https://img.example.com/blob.png"
  static let picture = "https://media.example.com/1.jpg"

  static func height(_ post: HomePost, _ width: CGFloat, _ size: DynamicTypeSize) -> CGFloat {
    HomeResolverLayoutTests.height(post, width: width, size: size)
  }

  /// A note of `author` at `second`.
  static func note(_ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
    HomeFixtures.event(author, second, tags: tags, content: content)
  }

  /// The quoting row as first shown, its note given as stored context (none: the note is not stored).
  static func row(quoting quoted: Event, context: [Event] = [], stored: Bool = true, second: Int64 = 100) throws
    -> HomePost
  {
    let quoting = HomeFixtures.event(poster, second, tags: [["q", quoted.id.hex]], content: "quoting")
    var home = HomeMaterializer(authors: [poster])
    _ = home.start([quoting], context: context + (stored ? [quoted] : []), cut: false)
    return try #require(home.post(quoting.id))
  }

  /// The display as the app has it before anything loaded; the display as it was.
  static func resetDisplay() -> (ImageCache?, Bool) {
    HomeRepostLayoutTests.resetDisplay()
  }

  static func scaled(_ value: CGFloat, _ style: UIFont.TextStyle, _ size: DynamicTypeSize) -> CGFloat {
    let category = UIContentSizeCategory(size)
    return UIFontMetrics(forTextStyle: style).scaledValue(
      for: value, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
  }

  /// Every state without a stored kind 1 not deleted is the small card at one height: loading, not found, couldn't
  /// load (with and without mobile data mode's load button), deleted, an unsupported kind.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func everySmallCardStateHasOneHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let display = ResolverDisplay.shared
    let note = Self.note(10, "the note")
    let article = HomeFixtures.event(Self.author, 11, kind: 30_023, tags: [["d", "a"]], content: "an article")
    var heights: [String: CGFloat] = [:]
    func measure(_ state: String, _ quoted: Event, mobileData: Bool = false, _ apply: (inout HomeMaterializer) -> Void)
      throws
    {
      let quoting = HomeFixtures.event(Self.poster, 100, tags: [["q", quoted.id.hex]], content: "quoting")
      var home = HomeMaterializer(authors: [Self.poster])
      _ = home.start([quoting], cut: false)
      apply(&home)
      display.mobileData = mobileData
      defer { display.mobileData = false }
      let row = try #require(home.post(quoting.id))
      #expect(HomeTimelineSource.layout(of: row).quote == .small, "\(state)")
      heights[state] = Self.height(row, width, size)
    }
    try measure("loading", note) { _ in }
    try measure("not found", note) { _ = $0.notesEnded(notFound: [note.id], failed: []) }
    try measure("failed", note) { _ = $0.notesEnded(notFound: [], failed: [note.id]) }
    try measure("not found in mobile data", note, mobileData: true) {
      _ = $0.notesEnded(notFound: [note.id], failed: [])
    }
    try measure("deleted", note) { _ = $0.ingest([HomeFixtures.deletion(Self.author, 20, of: [note.id]), note]) }
    try measure("unsupported", article) { _ = $0.ingest([article]) }
    #expect(Set(heights.values).count == 1, "width \(width), \(size): \(heights.sorted { $0.key < $1.key })")
  }

  /// The cover has one height whatever its reason (none, short, very long), and the reveal grows the card; the
  /// author's profiles (none, a long name and handle, thousands of emoji) leave the author line's height alone.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func theCoverAndTheAuthorLineHaveOneHeight(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let profiles: [Event?] = [
      nil,
      HomeFixtures.event(Self.author, 50, kind: 0, content: #"{"name":"C"}"#),
      HomeFixtures.event(
        Self.author, 51, kind: 0, tags: [["emoji", "blob", Self.blob]],
        content: #"{"display_name":"\#(String(repeating: "A long name :blob: ", count: 60))","#
          + #""name":"\#(String(repeating: "handle", count: 40))","picture":"\#(Self.blob)"}"#),
      HomeFixtures.event(
        Self.author, 52, kind: 0, tags: [["emoji", "blob", Self.blob]],
        content: #"{"display_name":"\#(String(repeating: ":blob:", count: 1_000))"}"#),
    ]
    var covers: Set<CGFloat> = []
    var notes: Set<CGFloat> = []
    for (index, reason) in ["", "spoiler", String(repeating: "a very long reason ", count: 30)].enumerated() {
      for (number, profile) in profiles.enumerated() {
        let quoted = Self.note(10 + Int64(index), "the note\nwith\nlines", tags: [["content-warning", reason]])
        let quoting = HomeFixtures.event(Self.poster, 100, tags: [["q", quoted.id.hex]], content: "quoting")
        var home = HomeMaterializer(authors: [Self.poster])
        _ = home.start([quoting], context: [quoted] + (profile.map { [$0] } ?? []), cut: false)
        let covered = try #require(home.post(quoting.id))
        #expect(HomeTimelineSource.layout(of: covered).quote == .covered)
        let coveredHeight = Self.height(covered, width, size)
        covers.insert(coveredHeight)
        #expect(home.revealQuote(of: quoting.id) == [quoting.id])
        let revealed = try #require(home.post(quoting.id))
        let revealedHeight = Self.height(revealed, width, size)
        #expect(revealedHeight != coveredHeight, "reason \(index), profile \(number): the reveal kept the height")
        notes.insert(revealedHeight)
      }
    }
    #expect(covers.count == 1, "width \(width), \(size): covers \(covers.sorted())")
    #expect(notes.count == 1, "width \(width), \(size): notes \(notes.sorted())")
  }

  /// The text grows a line at a time up to six lines; a longer text keeps six (its ellipsis), and two measures of the
  /// same row agree.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func theTextGrowsToSixLinesAndNoFurther(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    var heights: [Int: CGFloat] = [:]
    for lines in [1, 2, 3, 4, 5, 6, 7, 40] {
      let text = (1...lines).map { "L\($0)" }.joined(separator: "\n")
      let row = try Self.row(quoting: Self.note(Int64(lines), text))
      let first = Self.height(row, width, size)
      #expect(Self.height(row, width, size) == first, "\(lines) lines: two measures differ")
      heights[lines] = first
    }
    for lines in 2...6 {
      #expect((heights[lines] ?? 0) > (heights[lines - 1] ?? .infinity), "\(lines) lines: \(heights)")
    }
    #expect(heights[7] == heights[6] && heights[40] == heights[6], "width \(width), \(size): \(heights)")
    // A long paragraph that wraps is cut at six lines as well.
    let paragraph = try Self.row(quoting: Self.note(99, String(repeating: "a long wrapping quoted line ", count: 80)))
    #expect(Self.height(paragraph, width, size) == heights[6], "width \(width), \(size)")
  }

  /// The media take the normal post's frame at the card's width, below the text; the line of the note's own quote adds
  /// its one fixed height.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func theMediaAndTheQuoteLineAddTheirFixedParts(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let plain = Self.height(try Self.row(quoting: Self.note(10, "the note")), width, size)
    let padding = Self.scaled(TimelineLayoutPolicy.quoteCardPadding, .footnote, size)
    let column = width - 32 - Self.scaled(TimelineLayoutPolicy.avatarSize, .body, size) - 10
    let cardWidth = column - 2 * padding
    let mediaSpacing = Self.scaled(TimelineLayoutPolicy.quoteMediaSpacing, .footnote, size)
    let media = (0..<5).map { "https://media.example.com/\($0).jpg" }
    let cases: [(String, Event)] = [
      ("one with dim", Self.note(11, "the note \(media[0])", tags: [["imeta", "url \(media[0])", "dim 1200x800"]])),
      ("one without dim", Self.note(12, "the note \(media[1])")),
      ("two", Self.note(13, "the note \(media[0]) \(media[1])")),
      ("three", Self.note(14, "the note " + media.prefix(3).joined(separator: " "))),
      ("five", Self.note(15, "the note " + media.joined(separator: " "))),
    ]
    for (name, quoted) in cases {
      let row = try Self.row(quoting: quoted)
      let quotedPost = try #require(row.quotedPost)
      guard case .note(let layout?) = HomeTimelineSource.layout(of: row).quote, case .media(let items) = quotedPost.body
      else {
        Issue.record("\(name): no media layout")
        continue
      }
      let frame = HomeMediaGeometry.frameHeight(layout, media: items, width: cardWidth)
      let added = Self.height(row, width, size) - plain
      #expect(abs(added - (frame + mediaSpacing)) < 0.5, "\(name), width \(width), \(size): \(added) pt for \(frame)")
    }
    let nested = Self.note(20, "the note", tags: [["q", Self.note(1, "deeper").id.hex]])
    let withLine = Self.height(try Self.row(quoting: nested), width, size)
    let line =
      Self.scaled(TimelineLayoutPolicy.quoteNestedLineHeight, .footnote, size)
      + Self.scaled(TimelineLayoutPolicy.quoteCardSpacing, .footnote, size)
    #expect(abs(withLine - plain - line) < 0.5, "width \(width), \(size): \(withLine - plain) pt for \(line)")
  }

  /// The note arriving grows the small card, its deletion after it showed shrinks it back to the small card's height.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func theNoteArrivingGrowsTheCardAndItsDeletionShrinksIt(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = Self.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let quoted = Self.note(10, "the note\nwith\nlines")
    let quoting = HomeFixtures.event(Self.poster, 100, tags: [["q", quoted.id.hex]], content: "quoting")
    var home = HomeMaterializer(authors: [Self.poster])
    _ = home.start([quoting], cut: false)
    let loading = Self.height(try #require(home.post(quoting.id)), width, size)
    _ = home.ingest([quoted])
    let drawn = Self.height(try #require(home.post(quoting.id)), width, size)
    #expect(drawn > loading, "width \(width), \(size): \(loading) -> \(drawn)")
    _ = home.ingest([HomeFixtures.deletion(Self.author, 20, of: [quoted.id])])
    let deleted = try #require(home.post(quoting.id))
    #expect(HomeTimelineSource.layout(of: deleted).quote == .small)
    #expect(Self.height(deleted, width, size) == loading, "width \(width), \(size)")
  }
}
