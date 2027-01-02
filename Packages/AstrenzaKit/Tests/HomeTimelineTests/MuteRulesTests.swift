import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let me = TestSigner(label: "mute-me")
private let alice = TestSigner(label: "mute-alice")
private let bob = TestSigner(label: "mute-bob")

/// Which posts a mute covers (docs/spec.md, "Mutes").
struct MuteRulesTests {
  private func rules(_ items: MuteItem..., at time: Int64 = 0) -> MuteRules {
    MuteRules(items, account: me.publicKey, at: time, version: 1)
  }

  private func note(_ text: String, by author: TestSigner = alice, tags: [NostrKit.Tag] = []) -> Event {
    author.sign(createdAt: 100, kind: 1, tags: tags, content: text)
  }

  private func isMuted(_ event: Event, by rules: MuteRules) -> Bool { !rules.muted(among: [event]).isEmpty }

  @Test(arguments: [
    ("art", "Modern ART.", true), ("art", "start", false), ("art", "artist", false), ("Art", "ｍｏｄｅｒｎ ａｒｔ", true),
    ("AI", "生成AIは速い", true), ("AI", "said", false), ("ｶﾌｪ", "駅前のカフェで", true), ("猫", "子猫が", true),
    ("c++", "I like C++20", true), ("2024", "in 12024", false), ("good morning", "Good Morning all", true),
    ("कल", "कला", false), ("광고", "광고입니다", true), ("ギャンブル", "ｷﾞｬﾝﾌﾞﾙの話", true), ("ﾊﾟﾁﾝｺ", "パチンコ", true),
    ("❤️", "I❤NY", true), ("❤", "I❤️NY", true), ("don't", "I don’t", true), ("buy now", "buy\n now", true),
  ])
  func aWordIsFoundWithoutCaseOrWidthAndNotInsideAnother(word: String, text: String, isFound: Bool) {
    #expect(isMuted(note(text), by: rules(MuteItem(kind: .word, value: word))) == isFound)
  }

  @Test func aHashtagIsFoundInTheTagsAndInTheText() {
    let rules = rules(MuteItem(kind: .hashtag, value: "Nostr"))
    #expect(isMuted(note("tagged", tags: [["t", "NOSTR"]]), by: rules))
    #expect(isMuted(note("about #nostr."), by: rules))
    #expect(!isMuted(note("about nostr and #nostrich", tags: [["t", "nostrich"]]), by: rules))
    #expect(!isMuted(note("see https://example.com/page/#nostr and a#nostr"), by: rules))
    #expect(!isMuted(note("see https://example.com/page#nostr"), by: rules))
    let picture = self.rules(MuteItem(kind: .hashtag, value: "写真"))
    #expect(isMuted(note("#写真https://example.com/a.jpg"), by: picture))
    #expect(!isMuted(note("#写真集"), by: picture))
  }

  @Test func aPostOfMarksDoesNotStopTheRead() {
    let marks = note("a" + String(repeating: "\u{301}\u{316}", count: 100_000))
    let started = ContinuousClock.now
    #expect(!isMuted(marks, by: rules(MuteItem(kind: .word, value: "word"))))
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func aTimedItemEndsAtTheNextCompile() {
    let item = MuteItem(kind: .person, value: alice.publicKey.hex, until: 200)
    #expect(isMuted(note("before"), by: rules(item, at: 199)))
    #expect(!isMuted(note("after"), by: rules(item, at: 200)))
    // Whoever keeps it while the app is closed is told when. It has no end where another mute of the person has none.
    #expect(rules(item, at: 199).peopleEnds == [alice.publicKey: 200])
    let list = MuteItem(kind: .person, value: alice.publicKey.hex)
    #expect(rules(list, item, at: 199).peopleEnds == [alice.publicKey: .max])
  }

  @Test func aHiddenPostIsMutedAloneAndSoAreItsReposts() {
    let post = note("hidden")
    let answer = note("an answer", tags: [["e", post.id.hex, "", "root"], ["p", alice.publicKey.hex]])
    let repost = bob.sign(
      createdAt: 110, kind: 6, tags: [["e", post.id.hex], ["p", alice.publicKey.hex]], content: "")
    let rules = rules(MuteItem(kind: .post, value: post.id.hex))
    #expect(rules.muted(among: [post, answer, repost, note("another")]) == [post.id, repost.id])
  }

  /// By its address, which every version of it has.
  @Test func aHiddenArticleIsMutedInEveryVersionAndSoAreItsReposts() throws {
    func article(_ second: Int64, _ name: String = "a") -> Event {
      alice.sign(createdAt: second, kind: PostKinds.article, tags: [["d", name]], content: "text")
    }
    let address = try #require(article(100).articleAddress?.description)
    let repost = bob.sign(
      createdAt: 110, kind: 16, tags: [["e", article(50).id.hex], ["a", address], ["k", "30023"]], content: "")
    let item = MuteItem(kind: .post, value: address)
    #expect(MuteItem.items(stored: try MuteItem.storedForm(of: [item])) == [item], "it is not kept")
    let rules = rules(item)
    #expect(
      rules.muted(among: [article(100), article(200), article(200, "b"), repost])
        == [article(100).id, article(200).id, repost.id])
  }

  @Test func aMutedConversationCoversItsReplies() {
    let start = note("the start")
    let answer = note("an answer", by: bob, tags: [["e", start.id.hex, "", "root"]])
    let nested = note(
      "below it", by: bob, tags: [["e", start.id.hex, "", "root"], ["e", answer.id.hex, "", "reply"]])
    let quote = note("a quote", by: bob, tags: [["q", start.id.hex]])
    let repost = bob.sign(createdAt: 101, kind: 6, tags: [["e", start.id.hex]], content: "")
    let rules = rules(MuteItem(kind: .conversation, value: start.id.hex))
    #expect(rules.muted(among: [start, answer, nested, quote, repost]) == [start.id, answer.id, nested.id, repost.id])
  }

  @Test func ownPostsAreNeverMutedButARepostOfSomethingMutedIs() {
    let rules = rules(
      MuteItem(kind: .person, value: me.publicKey.hex), MuteItem(kind: .person, value: alice.publicKey.hex),
      MuteItem(kind: .word, value: "spoiler"), MuteItem(kind: .regex, value: "spoil"))
    let own = note("a spoiler of mine", by: me)
    let ownRepost = me.sign(
      createdAt: 101, kind: 6, tags: [["e", own.id.hex], ["p", alice.publicKey.hex]], content: "")
    // What a repost carries is the reposter's word only.
    let carried = bob.sign(
      createdAt: 101, kind: 6, tags: [["e", own.id.hex], ["p", me.publicKey.hex]], content: "a spoiler")
    #expect(rules.muted(among: [own, ownRepost, carried]) == [ownRepost.id])
    #expect(rules.people == [alice.publicKey])
  }

  /// Never for its emoji: a word muted in posts does not hide who liked something.
  @Test func aReactionIsMutedForWhoReactedAndForTheConversation() {
    let start = note("the start", by: bob)
    let own = note("my answer", by: me, tags: [["e", start.id.hex, "", "root"]])
    let other = note("elsewhere", by: me)
    func reaction(by author: TestSigner, to post: Event) -> Event {
      author.sign(createdAt: 200, kind: 7, tags: [["e", post.id.hex], ["p", me.publicKey.hex]], content: "🔥")
    }
    let rules = rules(
      MuteItem(kind: .person, value: alice.publicKey.hex), MuteItem(kind: .word, value: "🔥"),
      MuteItem(kind: .conversation, value: start.id.hex))
    let (byAlice, inside, outside) = (
      reaction(by: alice, to: other), reaction(by: bob, to: own), reaction(by: bob, to: other)
    )
    #expect(rules.muted(among: [own, other, byAlice, inside, outside]) == [byAlice.id, inside.id])
  }

  @Test func aPatternIsFoundAnywhereWithoutCase() {
    let rules = rules(MuteItem(kind: .regex, value: #".*\bbuy\b.*now"#))
    #expect(isMuted(note("Do it: BUY this right now"), by: rules))
    #expect(!isMuted(note("buyers know"), by: rules))
    // Long, but easy: it must not count as a runaway.
    #expect(isMuted(note(String(repeating: "word and\n", count: 1_700) + "buy it now"), by: rules))
  }

  @Test func aRunawayPatternLeavesOutThatPostOnly() {
    let trap = { note(String(repeating: "a", count: 60 + $0) + "!") }
    let (before, after) = (note("aaa"), note("aaaa"))
    let rules = rules(MuteItem(kind: .regex, value: "(a+)+$"))
    let started = ContinuousClock.now
    #expect(rules.muted(among: [before, trap(0), after]) == [before.id, after.id])
    #expect(rules.muted(among: [before] + (0..<50).map(trap) + [after]) == [before.id], "given up after some")
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func aLongListOfWordsIsNoRunaway() {
    let words = (0..<30).map { "keyword\($0)" }.joined(separator: "|")
    let text = String(repeating: "plain english text of some length ", count: 470)
    let rules = rules(MuteItem(kind: .regex, value: words))
    #expect(isMuted(note(text + "keyword29"), by: rules))
  }

  @Test(arguments: [
    (MuteItem.Kind.regex, "(", MuteRefusal.invalidPattern), (.regex, "a*", .matchesEverything),
    (.regex, ".", .matchesEverything), (.word, " \n", .empty),
    (.hashtag, "#", .empty), (.hashtag, "#two words", .hashtagWithSpaces),
  ])
  func whatCannotBeMutedIsRefused(kind: MuteItem.Kind, entry: String, refusal: MuteRefusal) {
    #expect(throws: refusal) { try MuteItem.checked(kind, entry) }
  }

  @Test func storedItemsThatCannotBeReadAreSkipped() throws {
    let items = [MuteItem(kind: .word, value: "one", until: 5), MuteItem(kind: .hashtag, value: "two")]
    let stored = try MuteItem.storedForm(of: items)
    let written = #"[{"kind":"word","until":5,"value":"one"},{"kind":"hashtag","value":"two"}]"#
    #expect(stored == Data(written.utf8))
    #expect(MuteItem.items(stored: stored) == items)
    let mixed = #"[{"kind":"word","value":"one"},{"kind":"later","value":"x"},7,{"kind":"regex","value":"("}]"#
    #expect(MuteItem.items(stored: Data(mixed.utf8)) == [MuteItem(kind: .word, value: "one")])
  }
}
