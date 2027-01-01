import HomeTimeline
import NostrKit
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A text with its quote in the middle, in a list (docs/spec.md, "A post in a list"), measured on the real row. Each is
/// compared with a row whose quote stands last, on the same machine.
@MainActor @Suite(.serialized)
struct HomeTextAroundQuoteTests {
  private static let quoted = HomeFixtures.event(HomeFixtures.key(9), 1, content: "the note that is quoted")

  /// How a line is written: Latin, Japanese, with an emoji, or Thai.
  nonisolated static let scripts = ["Line", "これは行です", "行 🔥", "สวัสดี"]

  /// The row's height with `before` lines, the quote, and `after` lines.
  private static func height(
    _ before: Int, _ after: Int, _ script: String, _ size: DynamicTypeSize, _ width: CGFloat = 402
  ) throws -> CGFloat {
    let address = try NostrURI.uri(for: .note(quoted.id))
    func lines(_ count: Int) -> [String] { count == 0 ? [] : (1...count).map { "\(script) \($0)" } }
    let content = (lines(before) + [address] + lines(after)).joined(separator: "\n")
    let event = HomeFixtures.event(HomePostTextTests.author, Int64(100 + before * 100 + after), content: content)
    return try HomePostTextTests.height(event, context: [quoted], width, size)
  }

  /// Both halves of a short sentence show, and up to ten lines all of them, however they are divided. From eleven on ten
  /// show, those before the quote first, and "Read more".
  @Test(arguments: HomeResolverLayoutTests.sizes, scripts)
  func theTenLinesAreForBothTexts(size: DynamicTypeSize, script: String) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let more = HomeQuoteCardLayoutTests.scaled(TimelineLayoutPolicy.readMoreHeight, .subheadline, size)
    let gap = RowLook().bodySpacing
    let last = try (1...12).map { try Self.height($0, 0, script, size) }
    // "words [quote] words": two lines, and the gap between two texts in place of the one between two lines.
    let two = try Self.height(1, 1, script, size) - last[1]
    #expect(two <= gap && two > gap - 4, "\(two) for the words after the quote")
    func expect(_ before: Int, _ after: Int, _ expected: CGFloat) throws {
      let height = try Self.height(before, after, script, size)
      #expect(abs(height - expected) < 1, "\(before) + \(after): \(height), not \(expected)")
    }
    try expect(4, 6, last[9] + two)
    try expect(9, 1, last[9] + two)
    try expect(0, 10, last[9])
    // Twelve lines and more: ten and "Read more".
    try expect(4, 8, last[9] + two + more)
    try expect(9, 3, last[9] + two + more)
    try expect(1, 200, last[9] + two + more)
    try expect(0, 12, last[11])
    // Nothing is left for the words after the quote: it folds above the card, as a text whose quote stands last.
    try expect(10, 1, last[11])
    try expect(12, 1, last[11])
  }

  /// The row's first measure knows where a text of any width wraps and folds.
  @Test(arguments: HomeResolverLayoutTests.sizes, HomeResolverLayoutTests.widths)
  func aLongSentenceFoldsAtTenLines(size: DynamicTypeSize, width: CGFloat) throws {
    let saved = HomeRepostLayoutTests.resetDisplay()
    defer { HomeRepostLayoutTests.restoreDisplay(saved) }
    let more = HomeQuoteCardLayoutTests.scaled(TimelineLayoutPolicy.readMoreHeight, .subheadline, size)
    let address = try NostrURI.uri(for: .note(Self.quoted.id))
    let long = String(repeating: "words that wrap somewhere ", count: 200)
    let event = HomeFixtures.event(HomePostTextTests.author, 99, content: "words before \(address) \(long)")
    let height = try HomePostTextTests.height(event, context: [Self.quoted], width, size)
    let ten = try Self.height(4, 6, "L", size, width)
    #expect(abs(height - ten - more) < 1, "\(height), ten lines \(ten)")
  }
}
