import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let author = TestSigner(label: "generated-differential")
private let noteA = (try? NostrURI.uri(for: .note(author.sign(createdAt: 1, kind: 1, content: "a").id))) ?? ""
private let noteB = (try? NostrURI.uri(for: .note(author.sign(createdAt: 2, kind: 1, content: "b").id))) ?? ""
private let npub = (try? NostrURI.uri(for: .npub(author.publicKey))) ?? ""
/// The NIP-19 example private key, the one the fixture scrub allows.
private let exampleNsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
private let tags: [NostrKit.Tag] = [
  ["emoji", "blob", "https://emoji.example.com/blob.png"],
  ["imeta", "url https://media.example.com/c", "m video/mp4"],
  ["imeta", "url https://media.example.com/写真.jpg"],
  ["imeta", "url https://日本.example/a.jpg"],
  ["imeta", "url https://müller.example/b.jpg"],
]

/// A fragment of the corpus and the row fields it changes on its own: each such fragment is a listed case of
/// `HomeTextDifferentialTests.changed` (decision 0002, "Rows that change").
private struct Fragment {
  let text: String
  let changes: Set<String>

  init(_ text: String, changes: Set<String> = []) {
    self.text = text
    self.changes = changes
  }

  /// A fragment holding a scheme: written against another fragment, the URL start and end rules apply.
  var holdsAScheme: Bool { text.contains("://") }
}

/// A URL's fields; the emoji runs are counted over the text.
private let urlFields: Set<String> = ["text", "media", "video", "link", "runs"]
/// Every field: a URL written against another fragment may start or end elsewhere, and nothing starts inside it.
private let adjacentURLFields: Set<String> = urlFields.union(["quote", "emoji"])

private let fragments: [Fragment] = [
  // Fragments the parser shows as the reference implementation does.
  Fragment("hello"), Fragment("世界"), Fragment("テスト"), Fragment("10:30"), Fragment(":"), Fragment(":blob:"),
  Fragment(":unknown:"), Fragment("#tag"), Fragment("#日本"), Fragment("＃タグ"), Fragment("#123"), Fragment("C#"),
  Fragment(noteA), Fragment(noteB), Fragment(npub), Fragment("nostr:"), Fragment(exampleNsec), Fragment("😀"),
  Fragment("https://example.com/page"), Fragment("https://example.com/two"),
  Fragment("https://media.example.com/a.jpg"), Fragment("https://media.example.com/b.mp4"),
  Fragment("https://media.example.com/c"), Fragment("https://media.example.com/写真.jpg"),
  Fragment("https://日本.example/a.jpg"), Fragment("https://müller.example/b.jpg"),
  Fragment("https://example.org/wiki/Foo_(bar)"), Fragment("https://example.com/page#frag"),
  Fragment("ftp://example.com/x.jpg"), Fragment("（"), Fragment("）"), Fragment("「"), Fragment("」"), Fragment(","),
  Fragment("."), Fragment("!"), Fragment("("), Fragment(")"), Fragment("\""), Fragment("\t"), Fragment("\u{00A0}"),
  Fragment("　"),
  // Fragments that are listed changes.
  Fragment("HTTPS://EXAMPLE.COM/PAGE", changes: ["link"]),
  Fragment("https://", changes: ["link"]),
  Fragment("https://example.com/page,", changes: ["link"]),
  Fragment("<https://example.com/page>", changes: ["link"]),
  Fragment("https://example.com/日本語", changes: ["link"]),
  Fragment("https://日本.example/page", changes: ["link"]),
  Fragment("https://_a.example/x.jpg", changes: urlFields),
  Fragment("https://media.example.com/IMG_写真.jpg", changes: urlFields),
  Fragment("https://media.example.com/2024年.jpg", changes: urlFields),
  Fragment("https://media.example.com/my-photo-é.jpg", changes: urlFields),
  Fragment("https://media.example.com/a_(写真).jpg", changes: urlFields),
  Fragment("https://müller.example/a.jpg", changes: urlFields),
  Fragment("https://müller.example/page", changes: ["link"]),
  Fragment("https://example.comを見て", changes: ["link"]),
  Fragment("https://example.com/を見て", changes: ["link"]),
  Fragment("https://example.com/search?q=日本", changes: ["link"]),
  Fragment("https://example.com/2024年/page", changes: ["link"]),
  Fragment("https://example写真.com/page", changes: ["link"]),
  Fragment("https://media.example.com/IMG・写真.jpg", changes: urlFields),
  Fragment("https://media.example.com/2024年.jpgを見て", changes: ["link"]),
  Fragment("https://media.example.com/img.jpg#見出し", changes: urlFields),
  Fragment("URL:https://example.com/page", changes: ["link"]),
  Fragment("https://media.example.com/a.jpg!", changes: urlFields),
  Fragment("https://media.example.com/d|e.jpg", changes: urlFields),
  Fragment("📷https://media.example.com/a.jpg", changes: urlFields),
  Fragment("https://example.com/:blob:/x", changes: ["emoji", "runs"]),
  Fragment("https://example.com/\(noteA)", changes: ["quote"]),
]

/// Between fragments: a space or a line break keeps them apart; none writes them against each other.
private let separators = [" ", " ", "\n", ""]

private struct SplitMix {
  var state: UInt64

  mutating func next(below bound: Int) -> Int {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((value ^ (value >> 31)) % UInt64(bound))
  }
}

struct HomeTextGeneratedDifferentialTests {
  /// Fixed-seed notes mixed from the corpus's fragments: every field that differs from the reference implementation
  /// is one a listed fragment or a URL written against a fragment allows, so an unlisted change fails here.
  @Test func mixedNotesDifferOnlyWhereAListedCaseAllows() {
    var random = SplitMix(state: 0xD1FF)
    var unexplained: [String] = []
    var differing = 0
    var used = Set<String>()
    for index in 0..<3_000 {
      var content = ""
      var allowed = Set<String>()
      var previous: Fragment?
      for _ in 0...random.next(below: 6) {
        let fragment = fragments[random.next(below: fragments.count)]
        used.insert(fragment.text)
        if let previous {
          let separator = separators[random.next(below: separators.count)]
          if separator.isEmpty && (previous.holdsAScheme || fragment.holdsAScheme) {
            allowed.formUnion(adjacentURLFields)
          }
          content += separator
        }
        content += fragment.text
        allowed.formUnion(fragment.changes)
        previous = fragment
      }
      let event = author.sign(createdAt: Int64(index), kind: 1, tags: tags, content: content)
      let lines = RowFields.changes(RowFields(reference: event), RowFields(parsed: event))
      if !lines.isEmpty { differing += 1 }
      let fields = Set(lines.map { String($0.prefix { $0 != ":" }) })
      if !fields.isSubset(of: allowed) { unexplained.append("\(content.debugDescription) \(lines)") }
    }
    #expect(used.count == fragments.count)
    #expect(differing > 100, "the mix reaches the listed changes")
    #expect(unexplained.isEmpty, "\(unexplained.count) notes differ where no listed case allows it")
    for note in unexplained.prefix(12) { Issue.record("\(note)") }
  }
}
