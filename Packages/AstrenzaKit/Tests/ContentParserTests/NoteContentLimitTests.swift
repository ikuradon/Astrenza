import NostrKit
import NostrTestSupport
import Testing

@testable import ContentParser

private let author = TestSigner(label: "content-limits")
private let noteURI =
  "nostr:" + ((try? NIP19Entity.note(author.sign(createdAt: 1, kind: 1, content: "q").id).bech32()) ?? "")
private let blob = "https://emoji.example.com/blob.png"

/// The parts cover the text exactly, in order, without overlap, each non-empty, on character boundaries; the parse is
/// the same every time; the caps hold.
func checkInvariants(_ content: NoteContent, sourceLocation: SourceLocation = #_sourceLocation) {
  let text = content.text
  var position = text.startIndex
  var tokens = 0
  var drawn = 0
  var distinct = Set<String>()
  for part in content.parts {
    #expect(part.range.lowerBound == position, sourceLocation: sourceLocation)
    #expect(!part.range.isEmpty, sourceLocation: sourceLocation)
    #expect(part.range.upperBound.samePosition(in: text) != nil, sourceLocation: sourceLocation)
    position = part.range.upperBound
    switch part.kind {
    case .text:
      continue
    case .url(let link):
      #expect(link.url.utf8.count <= content.limits.urlBytes, sourceLocation: sourceLocation)
      #expect(link.url == String(content[part]), sourceLocation: sourceLocation)
    case .reference:
      #expect(content[part].utf8.count <= content.limits.referenceBytes, sourceLocation: sourceLocation)
    case .hashtag:
      #expect(content[part].utf8.count <= content.limits.hashtagBytes, sourceLocation: sourceLocation)
    case .emoji(let shortcode, _):
      drawn += 1
      distinct.insert(shortcode)
    }
    tokens += 1
    #expect(
      text.utf8.distance(from: text.startIndex, to: part.range.upperBound) <= content.limits.contentBytes,
      sourceLocation: sourceLocation)
  }
  #expect(position == text.endIndex, sourceLocation: sourceLocation)
  #expect(tokens <= content.limits.tokens, sourceLocation: sourceLocation)
  #expect(content.parts.count <= 2 * content.limits.tokens + 1, sourceLocation: sourceLocation)
  #expect(drawn <= content.limits.emojiDrawn, sourceLocation: sourceLocation)
  #expect(distinct.count <= content.limits.emojiDistinct, sourceLocation: sourceLocation)
  for pair in zip(content.parts, content.parts.dropFirst()) {
    if case .text = pair.0.kind, case .text = pair.1.kind {
      Issue.record("two text parts in a row", sourceLocation: sourceLocation)
    }
  }
  let again = NoteContent(text, context: ContentContext(emoji: ["blob": blob]), limits: content.limits)
  #expect(
    describe(again)
      == describe(NoteContent(text, context: ContentContext(emoji: ["blob": blob]), limits: content.limits)))
}

private let displayTextCases: [(String, String)] = [
  ("a https://media.example.com/a.png b", "a b"),
  ("https://media.example.com/a.png b", "b"),
  ("a https://media.example.com/a.png", "a"),
  ("https://media.example.com/a.png https://media.example.com/b.png b", "b"),
  ("a https://media.example.com/a.png https://media.example.com/b.png b", "a b"),
  ("a  https://media.example.com/a.png  b", "a   b"),
  ("x\nhttps://media.example.com/a.png\ny", "x\n\ny"),
  ("画像　https://media.example.com/a.png", "画像"),
  ("見てhttps://media.example.com/a.png見て", "見て見て"),
  ("見てhttps://media.example.com/a.png y", "見て y"),
  ("(https://media.example.com/a.png)", "()"),
  ("link https://example.com/page stays", "link https://example.com/page stays"),
  ("  \n a \n  ", "a"),
]

struct NoteContentInvariantTests {
  @Test func theUTF16RangesMatchThePartsText() {
    let content = NoteContent(
      "👩‍👩‍👧 #タグ https://example.com/a 🇯🇵 :blob: \r\n é", context: ContentContext(emoji: ["blob": blob]))
    let ranges = content.utf16Ranges()
    #expect(ranges.count == content.parts.count)
    var offset = 0
    for (part, range) in zip(content.parts, ranges) {
      #expect(range.lowerBound == offset)
      #expect(range.count == content[part].utf16.count)
      offset = range.upperBound
    }
    #expect(offset == content.text.utf16.count)
  }

  @Test func aFixedSeedFuzzNeverTrapsAndKeepsTheInvariants() {
    // Pieces that meet at every boundary the rules look at.
    let pieces = [
      "https://", "http://", "HTTPS://", "example.com", "/", ".", ",", ")", "(", "]", "[", "#", "＃", ":", "blob",
      "nostr:",
      noteURI, "nsec1", " ", "\n", "\r\n", "　", "日本語", "タグ", "a", "1", "_", "-", "'", "\"", "é", "\u{301}",
      "👩‍👩‍👧", ".jpg", ".mp4", "?", "&", "%", "@", "~",
    ]
    var random = SplitMix(seed: 0x5EED)
    for _ in 0..<3_000 {
      let count = Int(random.next() % 40)
      let text = (0..<count).map { _ in pieces[Int(random.next() % UInt64(pieces.count))] }.joined()
      checkInvariants(NoteContent(text, context: ContentContext(emoji: ["blob": blob])))
      checkInvariants(NoteContent(text, context: ContentContext(emoji: ["blob": blob]), limits: tight))
    }
  }

  @Test func randomScalarsNeverTrap() {
    var random = SplitMix(seed: 0xC0FFEE)
    for _ in 0..<500 {
      let scalars = (0..<Int(random.next() % 200)).compactMap { _ in
        Unicode.Scalar(UInt32(random.next() % 0x3_0000))
      }
      var text = ""
      text.unicodeScalars.append(contentsOf: scalars)
      checkInvariants(NoteContent(text, context: ContentContext(emoji: ["blob": blob])))
    }
  }
}

/// Small caps, so the fuzz reaches every one of them.
private let tight = ContentLimits(
  contentBytes: 64, tokens: 5, urlBytes: 24, referenceBytes: 80, hashtagBytes: 8, emojiDrawn: 3, emojiDistinct: 1,
  unbrokenBytes: 16, nameBytes: 8)

/// A fixed-seed generator, the same on every platform.
struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

/// At and past each cap the parse stays within it and is the same every time.
struct NoteContentLimitTests {
  let limits = ContentLimits.standard

  @Test func contentPastTheParsedLengthIsOneTextPart() {
    let head = String(repeating: "word ", count: limits.contentBytes / 5)
    let atCap = NoteContent(head + "#late")
    #expect(!atCap.isComplete)
    #expect(describe(atCap).last == "text:\(head)#late")
    let within = NoteContent(String(head.dropLast(10)) + " #late")
    #expect(within.isComplete)
    #expect(describe(within).last == "tag:late")
    checkInvariants(atCap)
  }

  @Test func aTokenCutByTheParsedLengthStaysText() {
    let pad = String(repeating: "あ", count: (limits.contentBytes - 30) / 3)
    let content = NoteContent(pad + " https://example.com/" + String(repeating: "a", count: 100))
    #expect(content.link == nil)
    #expect(!content.isComplete)
    checkInvariants(content)
  }

  @Test func partsPastTheTokenCapAreText() {
    let text = (0..<(limits.tokens + 100)).map { "#t\($0)" }.joined(separator: " ")
    let content = NoteContent(text)
    let hashtags = content.parts.filter { if case .hashtag = $0.kind { true } else { false } }
    #expect(hashtags.count == limits.tokens)
    #expect(!content.isComplete)
    checkInvariants(content)
    let exactly = NoteContent((0..<limits.tokens).map { "#t\($0)" }.joined(separator: " "))
    #expect(exactly.isComplete)
  }

  @Test func aURLPastItsCapIsTextAndNothingInsideItIsAToken() {
    let path = String(repeating: "a", count: limits.urlBytes - "https://example.com/".utf8.count)
    let atCap = NoteContent("https://example.com/" + path)
    #expect(atCap.link?.utf8.count == limits.urlBytes)
    let past = NoteContent("https://example.com/" + path + "#tag:blob:", context: ContentContext(emoji: ["blob": blob]))
    #expect(past.link == nil)
    #expect(describe(past).count == 1)
    checkInvariants(past)
  }

  @Test func aHashtagPastItsCapIsText() {
    let name = String(repeating: "a", count: limits.hashtagBytes - 1)
    #expect(describe(NoteContent("#" + name)) == ["tag:\(name)"])
    #expect(describe(NoteContent("#" + name + "a")) == ["text:#\(name)a"])
  }

  @Test func aReferencePastItsCapIsText() {
    let tight = ContentLimits(referenceBytes: noteURI.utf8.count)
    #expect(NoteContent(noteURI, limits: tight).quote != nil)
    #expect(NoteContent("nostr:" + noteURI, limits: tight).quote == nil)
  }

  @Test func emojiPastTheDrawnAndDistinctCapsAreText() {
    let many = NoteContent(String(repeating: ":blob:", count: 80), context: ContentContext(emoji: ["blob": blob]))
    #expect(many.parts.filter { if case .emoji = $0.kind { true } else { false } }.count == limits.emojiDrawn)
    let shortcodes = (0..<30).map { "e\($0)" }
    let emoji = Dictionary(uniqueKeysWithValues: shortcodes.map { ($0, "https://emoji.example.com/\($0).png") })
    let distinct = NoteContent(shortcodes.map { ":\($0):" }.joined(), context: ContentContext(emoji: emoji))
    let drawn = distinct.parts.compactMap { part -> String? in
      if case .emoji(let shortcode, _) = part.kind { shortcode } else { nil }
    }
    #expect(drawn == Array(shortcodes.prefix(limits.emojiDistinct)))
  }

  @Test func anUnbrokenRunPastItsCapIsCutInTheDisplayText() {
    let atCap = String(repeating: "x", count: limits.unbrokenBytes)
    #expect(NoteContent(atCap).displayText == atCap)
    let past = NoteContent("a " + atCap + "yz b")
    #expect(past.displayText == "a " + atCap + "… b")
    // Japanese text breaks between its characters: no cut.
    let japanese = String(repeating: "あ", count: limits.unbrokenBytes)
    #expect(NoteContent(japanese).displayText == japanese)
  }

  @Test func aDisplayNameIsCutToItsCapOnACharacterBoundary() {
    let name = String(repeating: "名", count: 100)
    let cut = NoteContent.displayName(name)
    #expect(cut.utf8.count <= limits.nameBytes)
    #expect(name.hasPrefix(cut))
    #expect(cut.count == limits.nameBytes / 3)
    #expect(NoteContent.displayName("short") == "short")
  }

  @Test func extremeContentParsesTheSameEveryTime() {
    let inputs = [
      String(repeating: "https://media.example.com/a.jpg ", count: 2_000),
      String(repeating: "#tag ", count: 10_000),
      String(repeating: noteURI + " ", count: 1_000),
      String(repeating: ":blob:", count: 10_000),
      String(repeating: "x", count: 100_000),
      String(repeating: "e\u{301}", count: 20_000),
      String(repeating: "nostr:", count: 5_000),
      String(repeating: "(", count: 3_000) + "https://example.com/" + String(repeating: ")", count: 3_000),
    ]
    for text in inputs {
      let first = NoteContent(text, context: ContentContext(emoji: ["blob": blob]))
      let second = NoteContent(text, context: ContentContext(emoji: ["blob": blob]))
      #expect(first == second)
      #expect(first.displayText == second.displayText)
      #expect(first.displayText.utf8.count <= text.utf8.count + 3)
      checkInvariants(first)
    }
  }
}

struct DisplayTextTests {
  @Test(arguments: displayTextCases)
  func mediaURLsLeaveTheTextWithOneSpace(_ text: String, _ expected: String) {
    #expect(NoteContent(text).displayText == expected)
  }

  /// The first note referenced is the quote card, so it leaves the text; the next one stays, and so does the same text
  /// inside a word.
  @Test func theQuoteCardsReferenceLeavesTheText() {
    #expect(NoteContent("look \(noteURI) here").displayText == "look here")
    #expect(NoteContent("look\n\(noteURI)").displayText == "look")
    #expect(NoteContent("\(noteURI) \(noteURI)").displayText == noteURI)
    #expect(NoteContent("a https://media.example.com/a.png \(noteURI) b").displayText == "a b")
  }

  /// Japanese text is never cut, half-width katakana included: a line may break between any two of its characters.
  @Test(arguments: ["日本語", "ｱｲｳｴｵ", "カタカナ", "한국어", "＃１２３"])
  func wideTextIsNeverCut(_ unit: String) {
    let run = String(repeating: unit, count: 2_000)
    #expect(run.utf8.count > 4_096)
    #expect(NoteContent.cuttingUnbrokenRuns(run, bytes: 4_096) == run)
  }
}

/// Runs that start like a token and fail: each character is looked at a bounded number of times, whatever repeats.
private let failingRuns = [
  "https:///", "https://_", "https://(", "http://-/", "nostr:nostr:", "nostr:x", "#1", ":a", "#", "https://a/",
  "#日nostr:", "#日nostr:nostr:x", "#写https://_", "https://a/b写", "https://aé", "https://a/b写.jpg",
]

struct ScanLengthTests {
  @Test(arguments: failingRuns)
  func aRepeatedRunIsLookedAtALinearNumberOfTimes(_ unit: String) {
    let text = String(repeating: unit, count: 16_384 / unit.utf8.count)
    var scanner = ContentScanner(
      text: text, context: ContentContext(emoji: ["a": blob]), limits: .standard)
    scanner.scan()
    #expect(scanner.steps <= 4 * text.count, "\(scanner.steps) steps for \(text.count) characters")
  }

  /// Many `imeta` URLs that share a long start, and many URL starts that almost match them: the comparisons stop at
  /// a budget of the parsed length, and the run rule goes on alone.
  @Test func listedURLsAreComparedWithinABudget() throws {
    let listed = try (0..<200).map { index in
      try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/写真\(index).jpg"]))
    }
    let text = String(repeating: "https://media.example.com/写真x ", count: 400)
    var scanner = ContentScanner(text: text, context: ContentContext(attachments: listed), limits: .standard)
    scanner.scan()
    #expect(scanner.steps <= 4 * text.count + ContentLimits.standard.contentBytes, "\(scanner.steps) steps")
    let early = NoteContent("https://media.example.com/写真7.jpg", context: ContentContext(attachments: listed))
    #expect(early.media.first?.url == "https://media.example.com/写真7.jpg")
  }

  /// Many `imeta` URLs that each end in more of what a URL leaves out at its end, and a long run of it in the text:
  /// the characters looked at after each match count against the same budget.
  @Test func whatFollowsAListedURLIsLookedAtWithinTheBudget() throws {
    let listed = try (1...200).map { count in
      try #require(
        MediaAttachment(tag: ["imeta", "url https://a.example/" + String(repeating: "!", count: count)]))
    }
    let text = "https://a.example/" + String(repeating: "!", count: 16_000) + "x"
    var scanner = ContentScanner(text: text, context: ContentContext(attachments: listed), limits: .standard)
    scanner.scan()
    #expect(scanner.steps <= 4 * text.count + ContentLimits.standard.contentBytes, "\(scanner.steps) steps")
  }
}
