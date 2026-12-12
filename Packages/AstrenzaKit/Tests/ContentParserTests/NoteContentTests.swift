import NostrKit
import NostrTestSupport
import Testing

@testable import ContentParser

private let author = TestSigner(label: "content-author")
private let quoted = author.sign(createdAt: 1, kind: 1, content: "quoted")
private let other = author.sign(createdAt: 2, kind: 1, content: "other")
private let unrelated = author.sign(createdAt: 3, kind: 1, content: "unrelated")
private let note = (try? NIP19Entity.note(quoted.id).bech32()) ?? ""
private let otherNote = (try? NIP19Entity.note(other.id).bech32()) ?? ""
private let npub = (try? NIP19Entity.npub(author.publicKey).bech32()) ?? ""
private let nprofile =
  (try? NIP19Entity.nprofile(ProfilePointer(pubkey: author.publicKey, relays: ["wss://relay.example.com"])).bech32())
  ?? ""
private let nevent =
  (try? NIP19Entity.nevent(EventPointer(id: other.id, relays: [], author: author.publicKey, kind: 1)).bech32()) ?? ""
private let naddr =
  (try? NIP19Entity.naddr(
    AddressPointer(coordinate: EventCoordinate(kind: 30_023, pubkey: author.publicKey, identifier: "article"))
  ).bech32()) ?? ""
private let relay = "wss://relay.example.com"
private let address = EventCoordinate(kind: 30_023, pubkey: author.publicKey, identifier: "article").description
/// The NIP-19 example private key, the one the fixture scrub allows.
let exampleNsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
private let blob = "https://emoji.example.com/blob.png"
private let wave = "https://emoji.example.com/wave.png"

/// Each part as `kind:text`, the way the expectations below read.
func describe(_ content: NoteContent) -> [String] {
  content.parts.map { part in
    let text = String(content[part])
    switch part.kind {
    case .text: return "text:\(text)"
    case .url(let link):
      let role = link.isCard ? "+card" : link.isRepeat ? "+repeat" : ""
      return "\(link.kind):\(text)\(role)"
    case .reference(let reference): return (reference.isQuoteCard ? "quote:" : "ref:") + text
    case .hashtag(let hashtag): return "tag:\(hashtag.name)"
    case .emoji(let shortcode, _): return "emoji:\(shortcode)"
    }
  }
}

private func parts(_ text: String, emoji: [String: String] = [:], attachments: [MediaAttachment] = []) -> [String] {
  describe(NoteContent(text, context: ContentContext(attachments: attachments, emoji: emoji)))
}

private let urlEnds: [(String, [String])] = [
  ("see https://example.com/page.", ["text:see ", "link:https://example.com/page+card", "text:."]),
  ("https://example.com/page, more", ["link:https://example.com/page+card", "text:, more"]),
  ("why https://example.com/page?!", ["text:why ", "link:https://example.com/page+card", "text:?!"]),
  ("https://example.com/a?b=1&c=2.", ["link:https://example.com/a?b=1&c=2+card", "text:."]),
  ("(https://example.com/page)", ["text:(", "link:https://example.com/page+card", "text:)"]),
  ("https://example.org/wiki/Foo_(bar)", ["link:https://example.org/wiki/Foo_(bar)+card"]),
  (
    "(see https://example.org/wiki/Foo_(bar))",
    [
      "text:(see ", "link:https://example.org/wiki/Foo_(bar)+card", "text:)",
    ]
  ),
  ("[https://example.com/page]", ["text:[", "link:https://example.com/page+card", "text:]"]),
  ("https://[2001:db8::1]/x", ["link:https://[2001:db8::1]/x+card"]),
  ("<https://example.com/page>", ["text:<", "link:https://example.com/page+card", "text:>"]),
  ("\"https://example.com/page\"", ["text:\"", "link:https://example.com/page+card", "text:\""]),
  ("'https://example.com/page'", ["text:'", "link:https://example.com/page+card", "text:'"]),
  ("「https://example.com/page」", ["text:「", "link:https://example.com/page+card", "text:」"]),
  ("これ見てhttps://example.com/page", ["text:これ見て", "link:https://example.com/page+card"]),
  ("https://example.com/page見て", ["link:https://example.com/page+card", "text:見て"]),
  ("https://example.com/ 日本語", ["link:https://example.com/+card", "text: 日本語"]),
  ("（https://example.com/）", ["text:（", "link:https://example.com/+card", "text:）"]),
  ("https://example.com/page　次", ["link:https://example.com/page+card", "text:　次"]),
  ("https://example.com/page\r\nnext", ["link:https://example.com/page+card", "text:\r\nnext"]),
  ("HTTPS://EXAMPLE.COM/PAGE", ["link:HTTPS://EXAMPLE.COM/PAGE+card"]),
  ("https://example.com/page#section", ["link:https://example.com/page#section+card"]),
  ("https://example.com:443/a", ["link:https://example.com:443/a+card"]),
]

private let hashtagEdgeCases: [(String, [String])] = [
  ("#nostr", ["tag:nostr"]),
  ("#Nostr, #日本語。", ["tag:Nostr", "text:, ", "tag:日本語", "text:。"]),
  ("＃タグ です", ["tag:タグ", "text: です"]),
  ("テスト #nostr です", ["text:テスト ", "tag:nostr", "text: です"]),
  // A letter of any script continues a hashtag: Japanese text right after it is part of it.
  ("#nostrです", ["tag:nostrです"]),
  // A letter before the # (any script) means it is no hashtag.
  ("日本語#タグ", ["text:日本語#タグ"]),
  ("C# and a#b", ["text:C# and a#b"]),
  ("「#タグ」", ["text:「", "tag:タグ", "text:」"]),
  ("#123 #１２３ #_ #2024年", ["text:#123 #１２３ #_ ", "tag:2024年"]),
  ("#a_b-c", ["tag:a_b", "text:-c"]),
  ("&#123; /#x ##y", ["text:&#123; /#x ##y"]),
  ("#tag:blob:", ["tag:tag", "emoji:blob"]),
  ("# alone", ["text:# alone"]),
  ("#café", ["tag:café"]),
]

/// A hashtag ends where a `nostr:` URI begins, and where a web URL begins after a character that is not ASCII.
private let hashtagEndCases: [(String, [String])] = [
  ("#日本nostr:NOTE", ["tag:日本", "quote:nostr:NOTE"]),
  ("#asknostrnostr:NOTE", ["tag:asknostr", "quote:nostr:NOTE"]),
  ("#tagNOSTR:nostr:NPUB", ["tag:tag", "ref:NOSTR:nostr:NPUB"]),
  ("#Nostr: the protocol", ["tag:Nostr", "text:: the protocol"]),
  ("#nostrnostr:x", ["tag:nostrnostr", "text::x"]),
  ("#写真https://media.example.com/a.jpg", ["tag:写真", "image:https://media.example.com/a.jpg"]),
  ("#写真HTTP://example.com/page", ["tag:写真", "link:HTTP://example.com/page+card"]),
  ("#photohttps://example.com/page", ["tag:photohttps", "text:://example.com/page"]),
  ("#写真https", ["tag:写真https"]),
  ("#写真https://_", ["tag:写真https", "text:://_"]),
]

private let shortcodeEdgeCases: [(String, [String])] = [
  (":blob: and :blob::wave:", ["emoji:blob", "text: and ", "emoji:blob", "emoji:wave"]),
  (":unknown: :blob", ["text::unknown: :blob"]),
  (":blob:wave:", ["emoji:blob", "text:wave:"]),
  (":unknown:blob:", ["text::unknown", "emoji:blob"]),
  ("10:30 :", ["text:10:30 :"]),
  ("::blob::", ["text::", "emoji:blob", "text::"]),
  (":bl ob:", ["text::bl ob:"]),
  (":ｂｌｏｂ:", ["text::ｂｌｏｂ:"]),
  ("見て:blob:です", ["text:見て", "emoji:blob", "text:です"]),
]

private let referenceEdgeCases: [(String, [String])] = [
  // A doubled scheme (a paste mistake) is one reference, both schemes included.
  ("nostr:nostr:NOTE", ["quote:nostr:nostr:NOTE"]),
  ("NOSTR:NOTE.", ["quote:NOSTR:NOTE", "text:."]),
  ("見てnostr:NOTEです", ["text:見て", "quote:nostr:NOTE", "text:です"]),
  // Without the scheme, an entity is text (NIP-27 references are nostr: URIs).
  ("NOTE", ["text:NOTE"]),
  ("@NPUB", ["text:@NPUB"]),
  ("nostr:NOTEx", ["text:nostr:NOTEx"]),
  ("nostr:", ["text:nostr:"]),
  ("nostr:nostr:", ["text:nostr:nostr:"]),
]

/// An address written with characters a URL cannot hold: cut right after a `/` by a letter, mark or digit that is not
/// ASCII, or cut by `|`, `\`, `^`, a backtick, `{` or `}`, it stays text rather than link what the author did not write.
private let cutAddresses = [
  "https://example.com/日本語", "https://media.example.com/写真.jpg", "https://example.com/wiki/日本",
  "https://example.com/a|b.jpg", "https://example.com/{id}", "https://example.com/a^b", "https://example.com/a\\b",
  "https://example.com/a`b",
]

/// Notes with an `imeta` entry for a URL holding characters a URL in text cannot: the listed URL is media, whole.
private struct ListedMedia: Sendable, CustomTestStringConvertible {
  let text: String
  let url: String
  let expected: [String]

  init(_ text: String, _ url: String, _ expected: [String]) {
    self.text = text
    self.url = url
    self.expected = expected
  }

  var testDescription: String { "\(text.debugDescription) listing \(url)" }
}

private let listedMedia: [ListedMedia] = [
  ListedMedia(
    "look https://media.example.com/写真.jpg", "https://media.example.com/写真.jpg",
    ["text:look ", "image:https://media.example.com/写真.jpg"]),
  ListedMedia(
    "look https://media.example.com/a|b.jpg", "https://media.example.com/a|b.jpg",
    ["text:look ", "image:https://media.example.com/a|b.jpg"]),
  ListedMedia(
    "look https://media.example.com/abc!", "https://media.example.com/abc!",
    ["text:look ", "image:https://media.example.com/abc!"]),
  ListedMedia(
    "look https://media.example.com/abc!", "https://media.example.com/abc",
    ["text:look ", "image:https://media.example.com/abc", "text:!"]),
  ListedMedia(
    "https://media.example.com/写真.jpg見て", "https://media.example.com/写真.jpg",
    ["image:https://media.example.com/写真.jpg", "text:見て"]),
  ListedMedia(
    "(https://media.example.com/写真.jpg).", "https://media.example.com/写真.jpg",
    ["text:(", "image:https://media.example.com/写真.jpg", "text:)."]),
  // What follows could continue a URL: the entry is not this URL.
  ListedMedia(
    "https://media.example.com/写真.jpgx", "https://media.example.com/写真.jpg",
    ["text:https://media.example.com/写真.jpgx"]),
  ListedMedia(
    "https://media.example.com/写真.jpg/x", "https://media.example.com/写真.jpg",
    ["text:https://media.example.com/写真.jpg/x"]),
  // Compared by bytes: another case of the same letters is another URL.
  ListedMedia(
    "HTTPS://media.example.com/写真.jpg", "https://media.example.com/写真.jpg",
    ["text:HTTPS://media.example.com/写真.jpg"]),
]

struct WebURLTests {
  /// Where a URL ends: trailing punctuation, brackets and quotes around it, Japanese and full-width text next to it.
  @Test(arguments: urlEnds)
  func aURLEndsWhereItsCharactersEnd(_ text: String, _ expected: [String]) {
    #expect(parts(text) == expected)
  }

  @Test(arguments: [
    "https://", "https:// space", "https://.example.com", "ftp://example.com", "xhttps://example.com",
    "git+https://example.com", "ｈｔｔｐｓ://example.com", "https:/example.com", "mailto:a@example.com",
  ])
  func notAWebURL(_ text: String) {
    #expect(parts(text).allSatisfy { $0.hasPrefix("text:") })
  }

  @Test func mediaComesFromImetaOrTheExtensionAndEachURLGetsOneBox() throws {
    let attachment = try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/c", "m video/mp4"]))
    let text = "a https://media.example.com/a.JPG b https://media.example.com/c c https://media.example.com/a.JPG"
    #expect(
      parts(text, attachments: [attachment]) == [
        "text:a ", "image:https://media.example.com/a.JPG", "text: b ", "video:https://media.example.com/c",
        "text: c ", "image:https://media.example.com/a.JPG+repeat",
      ])
  }

  @Test func onlyTheFirstOtherLinkIsTheCard() {
    #expect(
      parts("https://example.com/one https://media.example.com/a.png https://example.com/two") == [
        "link:https://example.com/one+card", "text: ", "image:https://media.example.com/a.png", "text: ",
        "link:https://example.com/two",
      ])
  }

  @Test func anImetaEntryWithoutItsURLInTheTextStillGetsABoxAfterTheTextsBoxes() throws {
    let inText = try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/a.png"]))
    let only = try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/b", "m video/mp4"]))
    let notWeb = try #require(MediaAttachment(tag: ["imeta", "url blossom:abc"]))
    let content = NoteContent(
      "x https://media.example.com/a.png", context: ContentContext(attachments: [only, inText, notWeb, only]))
    #expect(content.media.map(\.url) == ["https://media.example.com/a.png", "https://media.example.com/b"])
    #expect(content.media.map(\.kind) == [.image, .video])
    let draft = NoteContent(
      "x", context: ContentContext(attachments: [only], boxesAttachmentsWithoutURL: false))
    #expect(draft.media.isEmpty)
  }

  @Test(arguments: cutAddresses)
  func anAddressCutByACharacterAURLCannotHoldIsText(_ text: String) {
    #expect(parts("see " + text) == ["text:see " + text])
  }

  @Test(arguments: listedMedia)
  fileprivate func aURLListedInImetaIsMediaWhole(_ input: ListedMedia) throws {
    let attachment = try #require(MediaAttachment(tag: ["imeta", "url \(input.url)"]))
    #expect(parts(input.text, attachments: [attachment]) == input.expected)
  }

  @Test func theLongestListedURLWinsAndARepeatGetsNoSecondBox() throws {
    let short = try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/写"]))
    let long = try #require(MediaAttachment(tag: ["imeta", "url https://media.example.com/写真.jpg"]))
    let text = "https://media.example.com/写真.jpg https://media.example.com/写 https://media.example.com/写真.jpg"
    #expect(
      parts(text, attachments: [short, long]) == [
        "image:https://media.example.com/写真.jpg", "text: ", "image:https://media.example.com/写", "text: ",
        "image:https://media.example.com/写真.jpg+repeat",
      ])
  }

  @Test func noTokenStartsInsideAURL() {
    #expect(
      parts("https://example.com/#tag/:blob:/nostr:\(note)", emoji: ["blob": blob]) == [
        "link:https://example.com/#tag/:blob:/nostr:\(note)+card"
      ])
  }
}

struct NostrReferenceTests {
  @Test func everyEntityButNsecIsAReference() {
    let text = "a nostr:\(npub) b nostr:\(nprofile) c nostr:\(nevent) d nostr:\(naddr) e"
    #expect(
      parts(text) == [
        "text:a ", "ref:nostr:\(npub)", "text: b ", "ref:nostr:\(nprofile)", "text: c ", "quote:nostr:\(nevent)",
        "text: d ", "ref:nostr:\(naddr)", "text: e",
      ])
  }

  @Test func theFirstNoteOrNeventIsTheQuoteCardUnlessAQTagNamesOne() {
    let text = "nostr:\(note) then nostr:\(otherNote)"
    #expect(parts(text) == ["quote:nostr:\(note)", "text: then ", "ref:nostr:\(otherNote)"])
    let tagged = NoteContent(text, context: ContentContext(quotes: [.event(id: other.id, relay: nil, author: nil)]))
    #expect(tagged.quote == other.id)
    #expect(describe(tagged) == ["ref:nostr:\(note)", "text: then ", "quote:nostr:\(otherNote)"])
    let elsewhere = NoteContent(
      text, context: ContentContext(quotes: [.event(id: unrelated.id, relay: nil, author: nil)]))
    #expect(describe(elsewhere).allSatisfy { !$0.hasPrefix("quote:") })
  }

  @Test(arguments: referenceEdgeCases)
  func referenceEdges(_ template: String, _ expected: [String]) {
    func fill(_ text: String) -> String {
      text.replacing("NOTE", with: note).replacing("NPUB", with: npub)
    }
    #expect(parts(fill(template)) == expected.map(fill))
  }

  @Test func aPrivateKeyStaysTextWithOrWithoutTheScheme() {
    for text in ["nostr:\(exampleNsec)", exampleNsec, "nostr:\(exampleNsec.uppercased())"] {
      #expect(parts(text) == ["text:\(text)"])
    }
    #expect(ContentScanner.isPrivateKeyPrefix("NSEC1abc"))
    #expect(!ContentScanner.isPrivateKeyPrefix(Substring(npub)))
  }

  /// Some clients write only the URI, without a `p` or `q` tag: the parts come from the content alone.
  @Test func referencesComeFromTheContentAloneWithoutTags() {
    let content = NoteContent("a nostr:\(npub) b nostr:\(nprofile) c nostr:\(note) d nostr:\(nevent) e nostr:\(naddr)")
    let references = content.parts.compactMap { part -> NostrReference? in
      if case .reference(let reference) = part.kind { reference } else { nil }
    }
    #expect(references.count == 5)
    #expect(content.quote == quoted.id)
    #expect(references.map(\.relays) == [[], [relay], [], [], []])
  }

  /// A `p` or `q` tag whose URI the text does not hold adds nothing inline; a `q` tag still gives the quote card
  /// (owner decision 2026-12-12).
  @Test func aTagWithoutItsURIAddsNoPart() {
    let tagged = author.sign(
      createdAt: 4, kind: 1, tags: [["p", author.publicKey.hex, relay], ["q", other.id.hex, relay], ["q", address]],
      content: "plain text")
    let content = NoteContent(event: tagged)
    #expect(describe(content) == ["text:plain text"])
    #expect(content.quote == other.id)
  }

  /// With both the URI and its tag, the reference keeps the entity's hints and adds the tag's, each once.
  @Test func aTagForAURIInTheTextAddsItsRelayHint() {
    let hint = "wss://hint.example.com"
    let tagged = author.sign(
      createdAt: 5, kind: 1,
      tags: [
        ["p", author.publicKey.hex, hint], ["p", author.publicKey.hex, relay], ["p", author.publicKey.hex],
        ["q", quoted.id.hex, hint], ["q", other.id.hex, ""], ["q", address, hint],
      ],
      content: "nostr:\(npub) nostr:\(nprofile) nostr:\(note) nostr:\(nevent) nostr:\(naddr)")
    let relays = NoteContent(event: tagged).parts.compactMap { part -> [String]? in
      if case .reference(let reference) = part.kind { reference.relays } else { nil }
    }
    #expect(relays == [[hint, relay], [relay, hint], [hint], [], [hint]])
  }

  @Test func aShortcodeRightAfterAFailedSchemeStillDraws() {
    #expect(parts("nostr:blob:", emoji: ["blob": blob]) == ["text:nostr", "emoji:blob"])
  }
}

struct HashtagTests {
  @Test(arguments: hashtagEdgeCases)
  func hashtagEdges(_ text: String, _ expected: [String]) {
    #expect(parts(text, emoji: ["blob": blob]) == expected)
  }

  @Test(arguments: hashtagEndCases)
  func aHashtagEndsWhereAReferenceOrAURLBegins(_ template: String, _ expected: [String]) {
    func fill(_ text: String) -> String {
      text.replacing("NOTE", with: note).replacing("NPUB", with: npub)
    }
    #expect(parts(fill(template)) == expected.map(fill))
  }

  /// A private key written as a hashtag never becomes a part or a `t` tag.
  @Test(arguments: ["#\(exampleNsec)", "#\(exampleNsec.uppercased())", "＃Nsec1abc", "#nsec1"])
  func aHashtagThatStartsLikeAPrivateKeyIsText(_ text: String) {
    #expect(parts("see " + text) == ["text:see " + text])
  }

  @Test func theTagValueIsLowercased() {
    #expect(Hashtag(name: "NoStr").tagValue == "nostr")
  }
}

struct CustomEmojiTests {
  @Test(arguments: shortcodeEdgeCases)
  func shortcodeEdges(_ text: String, _ expected: [String]) {
    #expect(parts(text, emoji: ["blob": blob, "wave": wave]) == expected)
  }

  /// A `nostr:` URI is no shortcode, even when the event has an emoji named `nostr`.
  @Test func theSchemeOfAReferenceIsNoShortcode() {
    let emoji = ["nostr": blob]
    #expect(parts("via:nostr:\(note)", emoji: emoji) == ["text:via:", "quote:nostr:\(note)"])
    #expect(parts(":NOSTR:nostr:\(npub)", emoji: ["NOSTR": blob]) == ["text::", "ref:NOSTR:nostr:\(npub)"])
    #expect(parts(":nostr: and :nostr:x", emoji: emoji) == ["emoji:nostr", "text: and ", "emoji:nostr", "text:x"])
  }

  @Test func withoutTheEventsEmojiAShortcodeIsText() {
    #expect(parts(":blob:") == ["text::blob:"])
  }
}
