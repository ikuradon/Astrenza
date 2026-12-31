import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import Compose
@testable import HomeTimeline

/// Letters that look otherwise (docs/spec.md, "The composer").
struct LetterStyleTests {
  private static let all = "ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz 0123456789"

  /// Nobody gets round a mute with them, and the search finds them.
  @Test(arguments: LetterStyle.allCases)
  func aMutedWordIsFoundInEveryStyle(_ style: LetterStyle) throws {
    let written = LetterStyle.write(Self.all, in: style)
    #expect(Set(written).isDisjoint(with: Self.all.filter(\.isLetter)))
    #expect(MuteText(written).scalars == MuteText(Self.all).scalars)
    #expect(LetterStyle.write(written, in: nil) == Self.all)
    #expect(try #require(MutedWord("bitcoin")).isIn(MuteText("why " + LetterStyle.write("Bitcoin", in: style) + "?")))
    for other in LetterStyle.allCases {
      #expect(LetterStyle.write(written, in: other) == LetterStyle.write(Self.all, in: other))
    }
  }

  /// What a post is found and reached by, and what is no plain letter, stays as it was typed, also where the selection
  /// begins or ends in it.
  @Test func whatIsNoPlainTextStaysAsItIs() throws {
    let alice = TestSigner(label: "letters-alice").publicKey
    let cat = try #require(CustomEmoji(tag: ["emoji", "cat", "https://media.example.com/cat.png"]))
    let dog = try #require(CustomEmoji(tag: ["emoji", "dog", "https://media.example.com/dog.png"]))
    let key = "nsec1" + String(repeating: "q", count: 58)
    let address = try NostrURI.uri(for: .npub(alice))
    var draft = PostDraft()
    _ = draft.mention(alice, named: "Al Bo", shortKey: "npub1")
    _ = draft.shortcode(for: cat)
    let kept = [
      "https://example.com/a?b=c", "@Al Bo", "#Tag", ":cat:", ":dog:", address, key, "1\u{FE0F}\u{20E3}", "写真é",
    ]
    draft.text = "ab " + kept.joined(separator: " cd ") + " :no: @al 12"
    func bold(_ range: Range<String.Index>) -> String { draft.letters(in: range, as: .bold, own: [dog]) }
    let whole = bold(draft.text.startIndex..<draft.text.endIndex)
    #expect(whole == "𝗮𝗯 " + kept.joined(separator: " 𝗰𝗱 ") + " :𝗻𝗼: @𝗮𝗹 𝟭𝟮")

    let link = try #require(draft.text.range(of: "example.com/a?b=c cd @Al"))
    #expect(bold(link) == "example.com/a?b=c 𝗰𝗱 @Al")
    #expect(draft.letterSample(in: link) == "cd")
    let inLink = try #require(draft.text.range(of: "example.com/a?b=c"))
    #expect(draft.letterSample(in: inLink) == nil)
    draft.text = whole
    #expect(draft.letters(in: whole.startIndex..<whole.endIndex, as: nil) == LetterStyle.write(whole, in: nil))
    #expect(LetterStyle.sample(of: "写真 𝗮𝗯cdefghij") == "abcdefgh" && LetterStyle.sample(of: "写真") == nil)
  }
}
