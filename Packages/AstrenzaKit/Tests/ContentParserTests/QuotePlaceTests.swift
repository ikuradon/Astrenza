import NostrKit
import NostrTestSupport
import Testing

@testable import ContentParser

private let author = TestSigner(label: "quote-place-author")
private let quoted = author.sign(createdAt: 1, kind: 1, content: "quoted")
private let other = author.sign(createdAt: 2, kind: 1, content: "other")
private let quote = (try? NostrURI.uri(for: .note(quoted.id))) ?? ""
private let second = (try? NostrURI.uri(for: .note(other.id))) ?? ""

/// A text, with `Q` for the quoted post's address and `O` for another post's; and what a row draws of it, `[Q]` for
/// the card. Without `[Q]` the card stands last.
private let places: [(String, [String])] = [
  ("Q is what I mean", ["[Q]", "is what I mean"]),
  ("Look at Q and wait", ["Look at", "[Q]", "and wait"]),
  ("Look at this\n\nQ\n\n\nand wait", ["Look at this", "[Q]", "and wait"]),
  ("見てQです", ["見て", "[Q]", "です"]),
  ("انظر Q هنا", ["انظر", "[Q]", "هنا"]),
  ("Look at Q 👀", ["Look at", "[Q]", "👀"]),
  ("Look at Q #tag", ["Look at", "[Q]", "#tag"]),
  // Nothing follows, or nothing that a card leaves in the text.
  ("Look at this\nQ", ["Look at this"]),
  ("Q", []),
  ("Look at Q https://media.example.com/a.png", ["Look at"]),
  // Punctuation is no text of its own.
  ("Look at (Q).", ["Look at ()."]),
  ("Look at Q …\u{200B}", ["Look at …\u{200B}"]),
  // One card: any other post, and the same one named again, stay links.
  ("one Q two O three", ["one", "[Q]", "two O three"]),
  ("one Q two Q", ["one", "[Q]", "two Q"]),
]

/// Where the card of a quote stands (docs/spec.md, "A post in a list").
struct QuotePlaceTests {
  @Test(arguments: places)
  func theCardStandsWhereThePostNamesIt(_ text: String, _ expected: [String]) {
    #expect(blocks(text) == expected)
    // Not a word gets lost, and the text that is read as one is the one it was.
    let content = NoteContent(filled(text))
    let words = blocks(text).filter { $0 != "[Q]" }.joined().filter { !$0.isWhitespace }
    #expect(words == named(content.displayText).filter { !$0.isWhitespace })
  }

  /// An opened post has a card for each of its quotes: the punctuation between two cards is nothing to read, and what is
  /// named again stays a link.
  @Test(arguments: [
    ("one Q two O three", ["one", "[Q]", "two", "[O]", "three"]),
    ("one Q, O two", ["one", "[Q]", "[O]", "two"]),
    ("Look at Q, O.", ["Look at ."]),
    ("Q one Q two O", ["[Q]", "one Q two"]),
  ])
  func eachOfSeveralCardsStandsInItsPlace(_ text: String, _ expected: [String]) {
    #expect(blocks(text, limits: ContentLimits(cards: 2)) == expected)
  }

  /// A `q` tag says which post it is, and has no place of its own.
  @Test func aTagAloneGivesTheCardNoPlace() {
    let tag = ContentContext(quotes: [.event(id: quoted.id, relay: nil, author: nil)])
    #expect(blocks("Look at this", context: tag) == ["Look at this"])
    #expect(blocks("one O two Q three", context: tag) == ["one O two", "[Q]", "three"])
  }

  private func blocks(
    _ text: String, context: ContentContext = ContentContext(), limits: ContentLimits = .standard
  ) -> [String] {
    NoteContent(filled(text), context: context, limits: limits).displayBlocks.map { block in
      switch block {
      case .text(let parts): named(parts.map(\.text).joined())
      case .quote(let post): post == .id(quoted.id) ? "[Q]" : "[O]"
      }
    }
  }

  private func filled(_ text: String) -> String {
    text.replacing("Q", with: quote).replacing("O", with: second)
  }

  private func named(_ text: String) -> String {
    text.replacing(quote, with: "Q").replacing(second, with: "O")
  }
}
