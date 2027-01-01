import Testing

@testable import NostrKit

/// What a reaction shows as (NIP-25, NIP-30), and which two are the same.
struct ReactionEmojiTests {
  private func reaction(_ content: String, _ tags: [NostrKit.Tag] = []) -> ReactionEmoji? {
    ReactionEmoji(reaction: Synthetic.event(kind: 7, tags: tags, content: content)) { $0.hasPrefix("https://") }
  }

  /// Words, nothing at all and a red heart in either form are the heart; a dislike is no reaction to show.
  @Test(arguments: ["+", "", "nice", "\u{2764}", "\u{2764}\u{FE0F}", "7", ":gone:"])
  func aLikeIsTheHeart(content: String) { #expect(reaction(content) == .heart) }

  @Test func aDislikeIsNone() { #expect(reaction("-") == nil) }

  @Test func anEmojiIsItselfInEveryForm() {
    #expect(reaction("\u{1F389} yes")?.content == "\u{1F389}")
    #expect(reaction("7\u{FE0F}\u{20E3}")?.content == "7\u{FE0F}\u{20E3}")
    #expect(reaction("\u{263A}") == reaction("\u{263A}\u{FE0F}"))
    #expect(reaction("\u{263A}")?.content == "\u{263A}\u{FE0F}")
    #expect(reaction("\u{1F44D}") != reaction("\u{1F44D}\u{1F3FD}"))
  }

  /// A picture is one emoji under any name, and its tag goes with a reaction like it.
  @Test func aCustomEmojiIsItsPicture() {
    let set = "30030:\(Synthetic.pubkeyA.hex):cats"
    let cat = reaction(":cat:", [["emoji", "cat", "https://example.com/cat.png", set]])
    #expect(cat?.content == ":cat:")
    #expect(cat?.custom?.tag == ["emoji", "cat", "https://example.com/cat.png", set])
    #expect(cat == reaction(":neko:", [["emoji", "neko", "https://example.com/cat.png"]]))
    #expect(cat != reaction(":cat:", [["emoji", "cat", "https://example.com/other.png"]]))
    #expect(reaction(":cat:", [["emoji", "cat", "http://example.com/cat.png"]]) == .heart, "cannot be drawn")
  }

  /// Somebody's picture is named by their key, which is longer than any other name.
  @Test func somebodysPictureIsAnEmoji() throws {
    let npub = try NIP19Entity.npub(Synthetic.pubkeyA).bech32()
    let found = reaction(":\(npub):", [["emoji", npub, "https://example.com/ann.png"]])
    #expect(found?.custom?.imageURL == "https://example.com/ann.png" && found != .heart)
    #expect(found?.custom?.person == Synthetic.pubkeyA)
    #expect(reaction(":cat:", [["emoji", "cat", "https://example.com/cat.png"]])?.custom?.person == nil)
  }
}
