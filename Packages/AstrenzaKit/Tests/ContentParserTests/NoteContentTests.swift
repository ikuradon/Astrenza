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

/// Each part as `kind:text`, the way the parser tests' expectations read.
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

func parts(_ text: String, emoji: [String: String] = [:], attachments: [MediaAttachment] = []) -> [String] {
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
  // Japanese text right after a link, a picture or a host is no part of the address.
  ("https://example.comを見て", ["link:https://example.com+card", "text:を見て"]),
  ("https://example.com/item/123を見て", ["link:https://example.com/item/123+card", "text:を見て"]),
  ("https://media.example.com/a.jpgと写真.jpg", ["image:https://media.example.com/a.jpg", "text:と写真.jpg"]),
  ("https://example.com/search?q=日本", ["link:https://example.com/search?q=+card", "text:日本"]),
  // A cut address that is no picture, or a picture name cut by a character that is no letter, links its ASCII start.
  ("https://example.com/2024年/page", ["link:https://example.com/2024+card", "text:年/page"]),
  ("https://media.example.com/IMG・写真.jpg", ["link:https://media.example.com/IMG+card", "text:・写真.jpg"]),
  ("https://example写真.com/page", ["link:https://example+card", "text:写真.com/page"]),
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
/// ASCII, cut by `|`, `\`, `^`, a backtick, `{` or `}`, a host cut by a Latin, Greek or Cyrillic letter, or a picture
/// whose name a letter that is not ASCII cuts, it stays text rather than link what the author did not write.
private let cutAddresses = [
  "https://example.com/日本語", "https://media.example.com/写真.jpg", "https://example.com/wiki/日本",
  "https://example.com/a|b.jpg", "https://example.com/{id}", "https://example.com/a^b", "https://example.com/a\\b",
  "https://example.com/a`b", "https://example.com/を見て", "https://example.com/blog/post/です",
  "https://müller.example/a.jpg", "https://müller.example/page", "https://cafe\u{301}.example/page",
  "https://mu\u{308}ller.example/a.jpg", "https://aλ.example/page", "https://example.рф/page",
  "https://media.example.com/IMG_写真.jpg",
  "https://media.example.com/2024年.jpg", "https://media.example.com/my-photo-é.jpg",
  "https://media.example.com/a_(写真).jpg).", "https://media.example.com/IMG_写真.jpg?w=1",
  "https://media.example.com/IMG_写真.MP4",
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
  // Whatever its host starts with.
  ListedMedia(
    "see https://日本.example/a.jpg", "https://日本.example/a.jpg", ["text:see ", "image:https://日本.example/a.jpg"]),
  ListedMedia(
    "see https://例え.example/写真.jpg", "https://例え.example/写真.jpg",
    ["text:see ", "image:https://例え.example/写真.jpg"]),
  ListedMedia(
    "see https://_a.example/x.jpg", "https://_a.example/x.jpg", ["text:see ", "image:https://_a.example/x.jpg"]),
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
    "https://日本.example/page", "https://_a.example/x.jpg",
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
    #expect(tagged.quote == other.postName)
    #expect(describe(tagged) == ["ref:nostr:\(note)", "text: then ", "quote:nostr:\(otherNote)"])
    let elsewhere = NoteContent(
      text, context: ContentContext(quotes: [.event(id: unrelated.id, relay: nil, author: nil)]))
    #expect(describe(elsewhere).allSatisfy { !$0.hasPrefix("quote:") })
  }

  /// An article is quoted by its address, in the text or in a `q` tag. No other address can be shown: it stays a link.
  @Test func anArticlesAddressIsTheQuoteCardToo() throws {
    let article = PostName.address(EventCoordinate(kind: 30_023, pubkey: author.publicKey, identifier: "article"))
    let inText = NoteContent("read nostr:\(naddr) and nostr:\(note)")
    #expect(inText.quote == article)
    #expect(describe(inText) == ["text:read ", "quote:nostr:\(naddr)", "text: and ", "ref:nostr:\(note)"])
    let coordinate = try #require(EventCoordinate(address))
    let tagged = ContentContext(quotes: [
      .address(coordinate, relay: nil), .event(id: other.id, relay: nil, author: nil),
    ])
    #expect(NoteContent("plain text", context: tagged).quote == article)
    let list = EventCoordinate(kind: 30_000, pubkey: author.publicKey, identifier: "people")
    let entity = try NIP19Entity.naddr(AddressPointer(coordinate: list)).bech32()
    #expect(parts("nostr:\(entity)") == ["ref:nostr:\(entity)"])
    #expect(NoteContent("a", context: ContentContext(quotes: [.address(list, relay: nil)])).quote == nil)
  }

  @Test(arguments: referenceEdgeCases)
  func referenceEdges(_ template: String, _ expected: [String]) {
    func fill(_ text: String) -> String {
      text.replacing("NOTE", with: note).replacing("NPUB", with: npub)
    }
    #expect(parts(fill(template)) == expected.map(fill))
  }

  @Test func findsURIsInText() {
    let text = "hi nostr:\(npub), see Nostr:\(note).\nnostr:npub1invalid nostr: nostr:nsec1x 日本nostr:\(npub)"
    #expect(
      parts(text) == [
        "text:hi ", "ref:nostr:\(npub)", "text:, see ", "quote:Nostr:\(note)",
        "text:.\nnostr:npub1invalid nostr: nostr:nsec1x 日本", "ref:nostr:\(npub)",
      ])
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
    #expect(content.quote == quoted.postName)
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
    #expect(content.quote == other.postName)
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

  /// Tag hints are kept once by bytes and at most three per key, event or address, however many tags repeat them.
  @Test func tagHintsAreKeptOnceAndCapped() {
    let composed = "wss://relay.example.com/caf\u{E9}"
    let decomposed = "wss://relay.example.com/cafe\u{301}"
    var tags: [NostrKit.Tag] = [["p", author.publicKey.hex, composed], ["p", author.publicKey.hex, composed]]
    tags.append(["p", author.publicKey.hex, decomposed])
    tags += (0..<4_000).map { ["p", author.publicKey.hex, "wss://relay.example.com/\($0)"] }
    tags += (0..<4_000).map { ["q", quoted.id.hex, "wss://relay.example.com/\($0)"] }
    let text = Array(repeating: "nostr:\(npub) nostr:\(note)", count: 50).joined(separator: " ")
    let content = NoteContent(event: author.sign(createdAt: 6, kind: 1, tags: tags, content: text))
    let relays = content.parts.compactMap { part -> [String]? in
      if case .reference(let reference) = part.kind { reference.relays } else { nil }
    }
    #expect(relays.count == 100)
    #expect(relays.first == [composed, decomposed, "wss://relay.example.com/0"])
    #expect(relays.last == ["wss://relay.example.com/0", "wss://relay.example.com/1", "wss://relay.example.com/2"])
  }

  @Test func aShortcodeRightAfterAFailedSchemeStillDraws() {
    #expect(parts("nostr:blob:", emoji: ["blob": blob]) == ["text:nostr", "emoji:blob"])
  }
}
