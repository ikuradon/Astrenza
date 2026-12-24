import Testing

@testable import NostrKit

/// NIP-10, NIP-18, NIP-30, NIP-36 and NIP-92 on the spec examples (nostr-protocol/nips at
/// 7b2b4633a305db26e8356bb5454a6c190ad6083e) and on synthetic tags.
struct ThreadingTests {
  static let root = Synthetic.idA.hex
  static let parent = Synthetic.idB.hex
  static let other = Synthetic.idC.hex
  static let author = Synthetic.pubkeyB.hex

  @Test func noETags() {
    let references = ThreadReferences(tags: [["p", Self.author]])
    #expect(references.root == nil)
    #expect(references.reply == nil)
    #expect(!references.isReply)
  }

  @Test func markedDirectReplyToRoot() {
    let references = ThreadReferences(tags: [["e", Self.root, "", "root"]])
    #expect(references.root?.id == Synthetic.idA)
    #expect(references.root?.relay == nil)
    #expect(references.reply?.id == Synthetic.idA)
    #expect(references.mentions.isEmpty)
  }

  @Test func markedNestedReply() {
    let references = ThreadReferences(tags: [
      ["e", Self.other, "wss://relay.example.com"],
      ["e", Self.root, "wss://relay.example.com", "root", Self.author],
      ["e", Self.parent, "", "reply"],
    ])
    #expect(references.root?.id == Synthetic.idA)
    #expect(references.root?.relay == "wss://relay.example.com")
    #expect(references.root?.author == Synthetic.pubkeyB)
    #expect(references.reply?.id == Synthetic.idB)
    #expect(references.mentions.map(\.id) == [Synthetic.idC])
  }

  @Test func markedReplyWithoutRoot() {
    let references = ThreadReferences(tags: [["e", Self.parent, "", "reply"], ["e", Self.other, "", "mention"]])
    #expect(references.root == nil)
    #expect(references.reply?.id == Synthetic.idB)
    #expect(references.mentions.map(\.marker) == ["mention"])
  }

  @Test func positionalOneTag() {
    let references = ThreadReferences(tags: [["e", Self.parent]])
    #expect(references.root?.id == Synthetic.idB)
    #expect(references.reply?.id == Synthetic.idB)
  }

  @Test func positionalTwoTags() {
    let references = ThreadReferences(tags: [["e", Self.root], ["e", Self.parent, "wss://relay.example.com"]])
    #expect(references.root?.id == Synthetic.idA)
    #expect(references.reply?.id == Synthetic.idB)
    #expect(references.reply?.relay == "wss://relay.example.com")
    #expect(references.mentions.isEmpty)
  }

  @Test func positionalManyTags() {
    let references = ThreadReferences(tags: [["e", Self.root], ["e", Self.other], ["e", Self.parent]])
    #expect(references.root?.id == Synthetic.idA)
    #expect(references.mentions.map(\.id) == [Synthetic.idC])
    #expect(references.reply?.id == Synthetic.idB)
  }

  /// A `mention`-marked tag is never part of the positional scheme (NIP-10: positional tags have no marker).
  @Test func mentionOnlyIsNotAReply() {
    let references = ThreadReferences(tags: [["e", Self.other, "", "mention"]])
    #expect(!references.isReply)
    #expect(references.root == nil)
    #expect(references.mentions.map(\.id) == [Synthetic.idC])
  }

  @Test func positionalWithAMentionMarkedTag() {
    let references = ThreadReferences(tags: [["e", Self.parent], ["e", Self.other, "", "mention"]])
    #expect(references.root?.id == Synthetic.idB)
    #expect(references.reply?.id == Synthetic.idB)
    #expect(references.mentions.map(\.id) == [Synthetic.idC])
  }

  @Test func nip01PubkeyInFourthElement() {
    let references = ThreadReferences(tags: [["e", Self.parent, "", Self.author]])
    #expect(references.reply?.author == Synthetic.pubkeyB)
    #expect(references.reply?.marker == nil)
  }

  /// An empty marker is the placeholder that keeps the author in the fifth element (NIP-10).
  @Test func emptyMarkerKeepsTheAuthorInTheFifthElement() {
    let references = ThreadReferences(tags: [["e", Self.parent, "", "", Self.author]])
    #expect(references.reply?.author == Synthetic.pubkeyB)
    #expect(references.reply?.marker == nil)
    #expect(references.root?.id == Synthetic.idB)
  }

  @Test func invalidIdsAreIgnored() {
    let references = ThreadReferences(tags: [["e", "not-hex", "", "root"], ["e"], ["e", Self.parent]])
    #expect(references.root?.id == Synthetic.idB)
    #expect(references.reply?.id == Synthetic.idB)
  }

  /// NIP-10 leaves a `root` marker beside an unmarked tag open; clients that write it answer the unmarked one.
  @Test func anUnmarkedTagBesideARootMarkerIsTheNoteAnswered() {
    let event = Synthetic.event(tags: [
      ["e", Self.root, "", "root"], ["e", Self.other], ["e", Self.parent, "wss://relay.example.com"],
    ])
    #expect(event.replyReferences?.root?.id == Synthetic.idA)
    #expect(event.replyReferences?.parent.id == Synthetic.idB)
    #expect(event.replyReferences?.parent.relay == "wss://relay.example.com")
    let twice = Synthetic.event(tags: [["e", Self.root, "", "root"], ["e", Self.root]])
    #expect(twice.replyReferences?.parent.marker == "root")
  }

  /// A quoted note named by a plain `e` tag too gives no position, whether a `q` tag or only the text says that it is
  /// quoted. Markers are believed whatever is quoted.
  @Test func aQuotedNoteIsNotTheOneAnswered() throws {
    func parent(_ tags: [NostrKit.Tag], _ text: String = "") -> EventID? {
      Synthetic.event(tags: tags, content: text).replyReferences?.parent.id
    }
    let quoted: NostrKit.Tag = ["e", Self.other]
    #expect(parent([["e", Self.root], quoted, ["q", Self.other]]) == Synthetic.idA)
    #expect(parent([["e", Self.root, "", "root"], quoted, ["q", Self.other]]) == Synthetic.idA)
    #expect(parent([quoted, ["q", Self.other]]) == nil)
    let pointer = EventPointer(id: Synthetic.idC, relays: ["wss://relay.example.com"], author: Synthetic.pubkeyB)
    for entity in [NIP19Entity.note(Synthetic.idC), .nevent(pointer)] {
      let link = try NostrURI.uri(for: entity)
      #expect(parent([quoted], "Look: \(link)、that") == nil)
      #expect(parent([quoted], link.uppercased()) == nil)
      #expect(parent([["e", Self.root], quoted], "\(link)") == Synthetic.idA)
    }
    let person = try NostrURI.uri(for: .npub(Synthetic.pubkeyB))
    #expect(parent([quoted], "Thanks \(person) nostr: x: note1") == Synthetic.idC)
    #expect(parent([["e", Self.other, "", "reply"], ["q", Self.other]]) == Synthetic.idC)
  }

  @Test func quotes() throws {
    let coordinate = "30023:\(Self.author):article"
    let event = Synthetic.event(tags: [
      ["q", Self.parent, "wss://relay.example.com", Self.author], ["q", coordinate], ["q", "bad"], ["q"],
    ])
    #expect(
      event.quotes == [
        .event(id: Synthetic.idB, relay: "wss://relay.example.com", author: Synthetic.pubkeyB),
        .address(try #require(EventCoordinate(coordinate)), relay: nil),
      ])
  }
}

struct RepostTests {
  @Test func kind6() throws {
    let embedded = Synthetic.event(id: Synthetic.idB, pubkey: Synthetic.pubkeyB, content: "original")
    let event = Synthetic.event(
      kind: 6, tags: [["e", Synthetic.idB.hex, "wss://relay.example.com"], ["p", Synthetic.pubkeyB.hex]],
      content: embedded.rawJSONString)
    let repost = try #require(Repost(event: event))
    #expect(repost.target?.id == Synthetic.idB)
    #expect(repost.target?.relay == "wss://relay.example.com")
    #expect(repost.targetAuthor == Synthetic.pubkeyB)
    #expect(repost.repostedKind == 1)
    #expect(try repost.embeddedEvent() == embedded)
  }

  @Test func kind16WithAddressAndEmptyContent() throws {
    let coordinate = "30023:\(Synthetic.pubkeyB.hex):d"
    let event = Synthetic.event(
      kind: 16, tags: [["k", "30023"], ["a", coordinate], ["e", Synthetic.idB.hex, ""]], content: "")
    let repost = try #require(Repost(event: event))
    #expect(repost.repostedKind == 30_023)
    #expect(repost.address == EventCoordinate(coordinate))
    #expect(repost.embeddedJSON == nil)
    #expect(try repost.embeddedEvent() == nil)
  }

  @Test func malformedRepostsDoNotTrap() {
    let event = Synthetic.event(kind: 6, tags: [["e"], ["p", "x"], ["a", "1:2"]], content: "{not json")
    let repost = Repost(event: event)
    #expect(repost?.target == nil)
    #expect(repost?.targetAuthor == nil)
    #expect(repost?.address == nil)
    #expect(throws: NostrDecodingError.self) { try repost?.embeddedEvent() }
    #expect(Repost(event: Synthetic.event(kind: 1)) == nil)
  }
}

struct CustomEmojiTests {
  /// The kind 1 example of NIP-30.
  @Test func specExample() throws {
    let author = "79c2cae114ea28a981e7559b4fe7854a473521a8d22a66bbab9fa248eb820ff6"
    let event = Synthetic.event(
      tags: [
        [
          "emoji", "ablobcatrainbow", "https://gleasonator.com/emoji/blobcat/ablobcatrainbow.png",
          "30030:\(author):blobcats",
        ],
        ["emoji", "disputed", "https://gleasonator.com/emoji/Fun/disputed.png"],
        ["emoji", "gleasonator", "https://gleasonator.com/emoji/Gleasonator/gleasonator.png"],
      ],
      content: "Hello :gleasonator: 😂 :ablobcatrainbow: :disputed: yolo")
    let emoji = event.customEmoji
    #expect(emoji.map(\.shortcode) == ["ablobcatrainbow", "disputed", "gleasonator"])
    #expect(emoji[0].setAddress?.identifier == "blobcats")
    #expect(emoji[0].setAddress?.kind == 30_030)
    #expect(emoji[1].setAddress == nil)
    #expect(event.customEmojiByShortcode["disputed"]?.imageURL == "https://gleasonator.com/emoji/Fun/disputed.png")
  }

  @Test func invalidTagsAreSkipped() {
    let event = Synthetic.event(tags: [
      ["emoji", "has space", "https://example.com/a.png"], ["emoji", "colon:", "https://example.com/a.png"],
      ["emoji", "", "https://example.com/a.png"], ["emoji", "nourl"], ["emoji", "empty", ""],
      ["emoji", "ok-1_2", "https://example.com/1.png", "bad address"],
      ["emoji", "ok-1_2", "https://example.com/2.png"],
    ])
    #expect(event.customEmoji.count == 2)
    #expect(event.customEmoji[0].setAddress == nil)
    #expect(event.customEmojiByShortcode["ok-1_2"]?.imageURL == "https://example.com/1.png")
  }
}

struct ContentWarningTests {
  @Test func specExample() {
    let event = Synthetic.event(
      tags: [
        ["t", "hastag"], ["L", "content-warning"], ["l", "reason", "content-warning"], ["L", "social.nos.ontology"],
        ["l", "NS-nud", "social.nos.ontology"], ["content-warning", "<optional reason>"],
      ],
      content: "sensitive content with #hastag\n")
    #expect(event.contentWarning == ContentWarning(reason: "<optional reason>"))
  }

  @Test func withoutReason() {
    #expect(Synthetic.event(tags: [["content-warning"]]).contentWarning == ContentWarning(reason: nil))
    #expect(Synthetic.event(tags: [["content-warning", ""]]).contentWarning == ContentWarning(reason: nil))
    #expect(Synthetic.event(tags: [["t", "content-warning"]]).contentWarning == nil)
  }
}

struct MediaAttachmentTests {
  /// The example of NIP-92.
  @Test func specExample() throws {
    let url = "https://nostr.build/i/my-image.jpg"
    let event = Synthetic.event(
      tags: [
        [
          "imeta", "url \(url)", "m image/jpeg", "blurhash eVF$^OI:${M{o#*0-nNFxakD-?xVM}WEWB%iNKxvR-oetmo#R-aen$",
          "dim 3024x4032", "alt A scenic photo overlooking the coast of Costa Rica",
          "x <sha256 hash as specified in NIP 94>", "fallback https://nostrcheck.me/alt1.jpg",
          "fallback https://void.cat/alt1.jpg",
        ]
      ],
      content: "More image metadata tests don’t mind me \(url)")
    let attachment = try #require(event.mediaAttachment(for: url))
    #expect(attachment.mimeType == "image/jpeg")
    #expect(attachment.dimensions == MediaAttachment.Dimensions(width: 3024, height: 4032))
    #expect(attachment.blurhash == "eVF$^OI:${M{o#*0-nNFxakD-?xVM}WEWB%iNKxvR-oetmo#R-aen$")
    #expect(attachment.alt == "A scenic photo overlooking the coast of Costa Rica")
    // The spec's placeholder is not a hash, so it is not taken as one.
    #expect(attachment.sha256 == nil)
    #expect(attachment.fallbacks == ["https://nostrcheck.me/alt1.jpg", "https://void.cat/alt1.jpg"])
    #expect(attachment.fields.count == 8)
  }

  /// Entries split at the first space scalar, so a value that starts with a combining mark keeps its key.
  @Test func valueStartingWithACombiningMark() throws {
    let event = Synthetic.event(tags: [["imeta", "url https://example.com/a.png", "alt \u{3099}x", "m \u{301}"]])
    let attachment = try #require(event.mediaAttachments.first)
    #expect(attachment.alt == "\u{3099}x")
    #expect(attachment.mimeType == "\u{301}")
  }

  @Test func toleratesUnknownAndMalformedEntries() throws {
    let hash = String(repeating: "ab", count: 32)
    let event = Synthetic.event(tags: [
      [
        "imeta", "url https://example.com/a.png", "dim 0x10", "x \(hash)", "size 1234", "novalue",
        "thumb https://example.com/t.png",
      ],
      ["imeta", "url https://example.com/b.png", "dim 10x", "m"],
      ["imeta", "m image/png"],
      ["imeta", "url "],
      ["imeta"],
    ])
    let attachments = event.mediaAttachments
    #expect(attachments.map(\.url) == ["https://example.com/a.png", "https://example.com/b.png"])
    #expect(attachments[0].dimensions == nil)
    #expect(attachments[0].sha256 == hash)
    #expect(attachments[0].fields.contains(MediaAttachment.Field(key: "size", value: "1234")))
    #expect(attachments[0].fields.contains(MediaAttachment.Field(key: "thumb", value: "https://example.com/t.png")))
    #expect(attachments[1].dimensions == nil)
    #expect(attachments[1].mimeType == nil)
  }

  @Test(arguments: [
    ("1x1", MediaAttachment.Dimensions(width: 1, height: 1)),
    ("640x480", MediaAttachment.Dimensions(width: 640, height: 480)),
  ])
  func dimensions(_ string: String, _ expected: MediaAttachment.Dimensions) {
    #expect(MediaAttachment.Dimensions(string) == expected)
  }

  @Test(arguments: ["", "x", "10", "10x", "x10", "-1x5", "1.5x2", "10X10", "1x2x3", "99999999999999999999x1"])
  func invalidDimensions(_ string: String) {
    #expect(MediaAttachment.Dimensions(string) == nil)
  }
}
