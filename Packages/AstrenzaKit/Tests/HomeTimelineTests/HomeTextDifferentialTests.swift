import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

#if !os(Linux)
  import DebugTimelineWorld
#endif

private let author = TestSigner(label: "differential-author")
private let quoted = author.sign(createdAt: 1, kind: 1, content: "quoted")
private let noteURI = (try? NostrURI.uri(for: .note(quoted.id))) ?? ""
private let npubURI = (try? NostrURI.uri(for: .npub(author.publicKey))) ?? ""
private let blob = "https://emoji.example.com/blob.png"
/// The NIP-19 example private key, the one the fixture scrub allows.
private let exampleNsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"

/// What a home row shows of a note's content: every field the row lays out or draws from it.
struct RowFields: Equatable {
  var text: String
  var media: [HomeMedia]
  var link: String?
  var quote: EventID?
  var emoji: [String: String]
  var runs: [HomeTextRun]

  init(reference event: Event) {
    let parsed = WordSplitHomeText(event: event)
    let emoji = event.customEmojiByShortcode.mapValues(\.imageURL)
    text = parsed.text
    media = parsed.media
    link = parsed.link
    quote = parsed.quote
    runs = WordSplitEmojiText.runs(parsed.text, emoji: emoji)
    self.emoji = runs.reduce(into: [:]) { drawn, run in
      if case .emoji(let shortcode, let url) = run { drawn[shortcode] = url }
    }
  }

  init(parsed event: Event) {
    let post = HomePost(event: event)
    text = post?.text ?? ""
    if case .media(let boxes)? = post?.body { media = boxes } else { media = [] }
    link = post?.link
    quote = post?.quote
    emoji = post?.emoji ?? [:]
    runs = HomeEmojiText.runs(text, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
  }

  /// One line per field that differs, `field: before -> after`.
  static func changes(_ before: RowFields, _ after: RowFields) -> [String] {
    var lines: [String] = []
    func note(_ field: String, _ lhs: String, _ rhs: String) {
      if lhs != rhs { lines.append("\(field): \(lhs) -> \(rhs)") }
    }
    note("text", before.text.debugDescription, after.text.debugDescription)
    note("media", before.media.map(\.url).description, after.media.map(\.url).description)
    note("video", before.media.map(\.isVideo).description, after.media.map(\.isVideo).description)
    note("link", before.link.debugDescription, after.link.debugDescription)
    note("quote", before.quote.debugDescription, after.quote.debugDescription)
    note("emoji", before.emoji.keys.sorted().description, after.emoji.keys.sorted().description)
    note("runs", "\(before.runs.count)", "\(after.runs.count)")
    return lines
  }
}

/// A note of the corpus and how the parser's row differs from the reference implementation's: one line per field that
/// differs, none for a field that is the same.
private struct Case: CustomTestStringConvertible, Sendable {
  let content: String
  let tags: [NostrKit.Tag]
  let changes: [String]

  init(_ content: String, tags: [NostrKit.Tag] = [], changes: [String] = []) {
    self.content = content
    self.tags = tags
    self.changes = changes
  }

  var event: Event { author.sign(createdAt: 2, kind: 1, tags: tags, content: content) }
  var testDescription: String { String(content.prefix(60)).debugDescription }
}

private let emojiTag: NostrKit.Tag = ["emoji", "blob", blob]
/// Past the parsed length (16,384 bytes).
private let pastTheParsedLength = String(repeating: "word ", count: 3_300)
/// A reference longer than its cap (2,048 bytes) that still decodes: an nevent with long relay hints.
private let longReference: String = {
  let relays = (0..<10).map { "wss://relay.example.com/\($0)/" + String(repeating: "r", count: 180) }
  return (try? NostrURI.uri(for: .nevent(EventPointer(id: quoted.id, relays: relays)))) ?? ""
}()
private let longMediaURL = "https://media.example.com/" + String(repeating: "a", count: 2_100) + ".jpg"

/// Notes where the reference implementation and the parser agree.
private let unchanged: [Case] = [
  Case("plain text\nwith two lines"),
  Case("  padded  \n\n  text  "),
  Case("look https://media.example.com/a.jpg\nand https://media.example.com/b.mp4 https://example.com/page"),
  Case(
    "with dim https://media.example.com/a.jpg",
    tags: [["imeta", "url https://media.example.com/a.jpg", "dim 1200x800", "m image/jpeg"]]),
  Case("clip", tags: [["imeta", "url https://media.example.com/c", "m video/mp4"]]),
  Case(
    "imeta mime decides https://media.example.com/c.jpg",
    tags: [["imeta", "url https://media.example.com/c.jpg", "m video/mp4"]]),
  Case("the same twice https://media.example.com/a.png https://media.example.com/a.png end"),
  Case("https://media.example.com/a.jpg\nhttps://media.example.com/a.jpg\n"),
  Case("https://media.example.com/a.png https://media.example.com/b.png"),
  Case("a  https://media.example.com/a.png  b"),
  Case("a https://media.example.com/a.png  b"),
  Case("https://media.example.com/a.png\n\nb"),
  Case("two links https://example.com/one https://example.com/two"),
  Case("a link https://example.com/page and media https://media.example.com/x.webp"),
  Case("query https://media.example.com/a.jpg?w=200 fragment https://media.example.com/b.mov#t=1"),
  Case("dot dir https://example.com/v1.2/page"),
  Case("https://example.com/en.wikipedia.org/wiki/Foo_(bar)"),
  Case("https://example.com/page#section"),
  Case("quote \(noteURI) here"),
  Case("quote tag wins \(noteURI)", tags: [["q", quoted.id.hex]]),
  Case("mention \(npubURI) here"),
  Case("mention with its tag \(npubURI)", tags: [["p", author.publicKey.hex, "wss://relay.example.com"]]),
  Case("quoted only by its tag", tags: [["q", quoted.id.hex, "wss://relay.example.com"]]),
  Case("mentioned only by a tag", tags: [["p", author.publicKey.hex]]),
  Case("doubled nostr:\(noteURI)"),
  Case("a bare note1 stays text: \(String(noteURI.dropFirst(6)))"),
  Case("nostr:\(exampleNsec) and \(exampleNsec)"),
  Case("hi :blob: and :blob::blob: :unknown: 10:30 :", tags: [emojiTag]),
  Case(":blob:blob: :blob", tags: [emojiTag]),
  Case(String(repeating: ":blob:", count: 80), tags: [emojiTag]),
  Case("#nostr #日本語 #123 C# a#b ＃タグ"),
  Case("ｈｔｔｐｓ://example.com full-width scheme stays text"),
  Case("ftp://example.com/file.jpg is no web URL"),
  Case("mobile data :note: 1", tags: [["emoji", "note", "https://emoji.example.com/note.png"]]),
  // A media URL its `imeta` entry lists is media whole, whatever characters it holds.
  Case(
    "look https://media.example.com/写真.jpg",
    tags: [["imeta", "url https://media.example.com/写真.jpg"]]),
  Case("look https://media.example.com/a|b.jpg", tags: [["imeta", "url https://media.example.com/a|b.jpg"]]),
  Case("look https://media.example.com/abc!", tags: [["imeta", "url https://media.example.com/abc!"]]),
  Case("see https://日本.example/a.jpg", tags: [["imeta", "url https://日本.example/a.jpg"]]),
  Case("see https://例え.example/写真.jpg", tags: [["imeta", "url https://例え.example/写真.jpg"]]),
  Case("see https://_a.example/x.jpg", tags: [["imeta", "url https://_a.example/x.jpg"]]),
  // A hashtag ends where a reference begins.
  Case("#日本\(noteURI)"),
  Case("#asknostr\(noteURI)"),
]

/// Notes where the parser's rules change the row on purpose, with every field that changes (decision 0002, "Content
/// parser", "Rows that change").
private let changed: [Case] = [
  // Trailing punctuation is no part of a URL.
  Case(
    "see https://example.com/page, and more",
    changes: [#"link: Optional("https://example.com/page,") -> Optional("https://example.com/page")"#]),
  Case(
    "why https://example.com/page?",
    changes: [#"link: Optional("https://example.com/page?") -> Optional("https://example.com/page")"#]),
  Case(
    "look: https://media.example.com/a.jpg!",
    changes: [
      #"text: "look: https://media.example.com/a.jpg!" -> "look: !""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
      #"link: Optional("https://media.example.com/a.jpg!") -> nil"#,
    ]),
  // A URL starts after any character that cannot be part of a scheme, and brackets and quotes around it are no part
  // of it.
  Case("<https://example.com/page>", changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  Case(#""https://example.com/page""#, changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  Case("[https://example.com/page]", changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  Case("「https://example.com/page」", changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  // Japanese text, a full-width space, a tab or a CRLF line end next to a URL ends it.
  Case(
    "これ見てhttps://media.example.com/a.jpg",
    changes: [
      #"text: "これ見てhttps://media.example.com/a.jpg" -> "これ見て""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  Case(
    "https://media.example.com/a.jpg見て",
    changes: [
      #"text: "https://media.example.com/a.jpg見て" -> "見て""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
      #"link: Optional("https://media.example.com/a.jpg見て") -> nil"#,
    ]),
  Case("https://example.com/日本語", changes: [#"link: Optional("https://example.com/日本語") -> nil"#]),
  Case(
    "https://example.com/page　次",
    changes: [#"link: Optional("https://example.com/page　次") -> Optional("https://example.com/page")"#]),
  Case(
    "画像　https://media.example.com/a.jpg",
    changes: [
      #"text: "画像　https://media.example.com/a.jpg" -> "画像""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  Case(
    "a\thttps://media.example.com/a.jpg",
    changes: [
      #"text: "a\thttps://media.example.com/a.jpg" -> "a""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  Case(
    "a https://media.example.com/a.jpg\r\nb",
    changes: [
      #"text: "a https://media.example.com/a.jpg\r\nb" -> "a\r\nb""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
      #"link: Optional("https://media.example.com/a.jpg\r\nb") -> nil"#,
    ]),
  Case(
    "https://example.com/a.jpg\u{301} combining",
    changes: [#"link: Optional("https://example.com/a.jpǵ") -> Optional("https://example.com/a.jp")"#]),
  // The scheme is case-insensitive; an empty authority is no URL.
  Case("HTTPS://EXAMPLE.COM/PAGE", changes: [#"link: nil -> Optional("HTTPS://EXAMPLE.COM/PAGE")"#]),
  Case("https://", changes: [#"link: Optional("https://") -> nil"#]),
  // Nothing starts inside a URL: no shortcode, no quote.
  Case("https://example.com/:blob:/x", tags: [emojiTag], changes: [#"emoji: ["blob"] -> []"#, "runs: 3 -> 1"]),
  Case("https://example.com/\(noteURI)", changes: ["quote: Optional(\(quoted.id)) -> nil"]),
  // Without an `imeta` entry, an address cut by a character a URL cannot hold stays text.
  Case(
    "look https://media.example.com/写真.jpg",
    changes: [
      #"text: "look" -> "look https://media.example.com/写真.jpg""#,
      #"media: ["https://media.example.com/写真.jpg"] -> []"#,
      #"video: [false] -> []"#,
    ]),
  Case(
    "look https://media.example.com/a|b.jpg",
    changes: [
      #"text: "look" -> "look https://media.example.com/a|b.jpg""#,
      #"media: ["https://media.example.com/a|b.jpg"] -> []"#,
      #"video: [false] -> []"#,
    ]),
  // Without an `imeta` entry, a host that does not start with an ASCII letter, a digit or `[` is no URL.
  Case("see https://日本.example/page", changes: [#"link: Optional("https://日本.example/page") -> nil"#]),
  Case(
    "see https://_a.example/x.jpg",
    changes: [
      #"text: "see" -> "see https://_a.example/x.jpg""#,
      #"media: ["https://_a.example/x.jpg"] -> []"#,
      #"video: [false] -> []"#,
    ]),
  // A hashtag ends where a web URL begins after a character that is not ASCII.
  Case(
    "#写真https://media.example.com/a.jpg",
    changes: [
      ##"text: "#写真https://media.example.com/a.jpg" -> "#写真""##,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  // A URL starts after any character that cannot be part of a scheme: a colon, an equals sign, an emoji, a
  // no-break space, full-width brackets.
  Case("URL:https://example.com/page", changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  Case("（https://example.com/page）", changes: [#"link: nil -> Optional("https://example.com/page")"#]),
  Case(
    "📷https://media.example.com/a.jpg",
    changes: [
      #"text: "📷https://media.example.com/a.jpg" -> "📷""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  Case(
    "see=https://media.example.com/a.jpg",
    changes: [
      #"text: "see=https://media.example.com/a.jpg" -> "see=""#,
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  Case(
    "a\u{00A0}https://media.example.com/a.jpg",
    changes: [
      "text: \("a\u{00A0}https://media.example.com/a.jpg".debugDescription) -> \"a\"",
      #"media: [] -> ["https://media.example.com/a.jpg"]"#,
      #"video: [] -> [false]"#,
    ]),
  // Past the caps: no part is looked for after the parsed length or the part cap, and a URL or reference over its
  // cap is text.
  Case(
    pastTheParsedLength + "https://example.com/page \(noteURI)",
    changes: [#"link: Optional("https://example.com/page") -> nil"#, "quote: Optional(\(quoted.id)) -> nil"]),
  Case(pastTheParsedLength + ":blob:", tags: [emojiTag], changes: [#"emoji: ["blob"] -> []"#, "runs: 2 -> 1"]),
  Case(
    (0..<500).map { "#t\($0)" }.joined(separator: " ") + " :blob:", tags: [emojiTag],
    changes: [#"emoji: ["blob"] -> []"#, "runs: 2 -> 1"]),
  Case("quote " + longReference, changes: ["quote: Optional(\(quoted.id)) -> nil"]),
  Case(
    "look " + longMediaURL,
    changes: [
      "text: \"look\" -> \(("look " + longMediaURL).debugDescription)",
      "media: [\(longMediaURL.debugDescription)] -> []",
      "video: [false] -> []",
    ]),
  // A reference's scheme is no shortcode, even with an emoji named `nostr`.
  Case("via:\(noteURI)", tags: [["emoji", "nostr", blob]], changes: [#"emoji: ["nostr"] -> []"#, "runs: 3 -> 1"]),
]

struct HomeTextDifferentialTests {
  @Test(arguments: unchanged)
  fileprivate func theRowIsTheSame(_ input: Case) {
    let event = input.event
    #expect(RowFields.changes(RowFields(reference: event), RowFields(parsed: event)) == [])
  }

  @Test(arguments: changed)
  fileprivate func anIntendedChangeIsExactlyTheListedOne(_ input: Case) {
    let event = input.event
    #expect(RowFields.changes(RowFields(reference: event), RowFields(parsed: event)) == input.changes)
  }

  @Test func theCapCasesAreWhatTheyClaim() throws {
    #expect(pastTheParsedLength.utf8.count > 16_384)
    #expect(longReference.utf8.count > 2_048)
    guard case .nevent(let pointer) = try NostrURI.entity(from: longReference) else {
      Issue.record("not an nevent")
      return
    }
    #expect(pointer.id == quoted.id)
    #expect(longMediaURL.utf8.count > 2_048)
  }

  // The caps change a row only past them (decision 0002, "Content parser", "Caps").

  @Test func aMediaURLPastTheParsedLengthStaysText() {
    let content = String(repeating: "word ", count: 4_000) + "https://media.example.com/late.jpg"
    let event = Case(content).event
    #expect(RowFields(reference: event).media.map(\.url) == ["https://media.example.com/late.jpg"])
    let after = RowFields(parsed: event)
    #expect(after.media.isEmpty)
    #expect(after.text == content)
  }

  @Test func mediaPastThePartCapStayText() {
    // Short enough that all of them are within the parsed length.
    let urls = (0..<520).map { "https://example.com/\($0).jpg" }
    let event = Case(urls.joined(separator: " ")).event
    #expect(event.content.utf8.count < 16_384)
    #expect(RowFields(reference: event).media.count == 520)
    let after = RowFields(parsed: event)
    #expect(after.media.map(\.url) == Array(urls.prefix(500)))
    #expect(after.text == urls.dropFirst(500).joined(separator: " "))
  }

  @Test func aURLPastItsCapIsNoLink() {
    let url = "https://example.com/" + String(repeating: "a", count: 3_000)
    let event = Case("long " + url).event
    #expect(RowFields(reference: event).link == url)
    let after = RowFields(parsed: event)
    #expect(after.link == nil)
    #expect(after.text == "long " + url)
  }

  @Test func anUnbrokenRunPastItsCapIsCut() {
    let event = Case(String(repeating: "x", count: 5_000)).event
    #expect(RowFields(reference: event).text.count == 5_000)
    #expect(RowFields(parsed: event).text == String(repeating: "x", count: 4_096) + "…")
  }

  @Test func aDisplayNamePastItsCapIsCut() {
    let name = String(repeating: "n", count: 300)
    #expect(HomeProfile(name: name, picture: nil).name == String(repeating: "n", count: 256))
    #expect(HomeProfile(name: "short", picture: nil).name == "short")
  }

  #if !os(Linux)
    /// Every note of the seeded home worlds (the real-data workload's and the gate's) keeps its row.
    @Test(arguments: 1...20)
    func theSeededHomeWorldsKeepEveryRow(_ seed: UInt64) {
      let plan = HomeWorldPlan(seed: seed)
      var events = plan.history.keys.sorted { $0.string < $1.string }.flatMap { plan.history[$0] ?? [] }
      events += plan.preloaded
      for timed in plan.timeline {
        switch timed.action {
        case .publish(let event, _), .storeTarget(let event): events.append(event)
        default: break
        }
      }
      let notes = events.filter { $0.kind == 1 }
      #expect(notes.count > 50)
      for note in notes {
        #expect(
          RowFields.changes(RowFields(reference: note), RowFields(parsed: note)) == [],
          "\(note.content.debugDescription)")
      }
    }
  #endif
}
