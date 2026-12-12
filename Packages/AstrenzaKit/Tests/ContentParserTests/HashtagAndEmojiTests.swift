import NostrKit
import NostrTestSupport
import Testing

@testable import ContentParser

private let author = TestSigner(label: "hashtag-author")
private let note = (try? NIP19Entity.note(author.sign(createdAt: 1, kind: 1, content: "quoted").id).bech32()) ?? ""
private let npub = (try? NIP19Entity.npub(author.publicKey).bech32()) ?? ""
private let blob = "https://emoji.example.com/blob.png"
private let wave = "https://emoji.example.com/wave.png"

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
