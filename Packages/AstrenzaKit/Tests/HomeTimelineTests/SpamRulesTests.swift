import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let me = TestSigner(label: "spam-me")
private let friend = TestSigner(label: "spam-friend")
private let stranger = TestSigner(label: "spam-stranger")
private let other = TestSigner(label: "spam-other")

/// What looks like spam (docs/spec.md, "Search and hashtags"), in a list that takes one post in after another.
struct SpamRulesTests {
  private static let names = (0...SpamRules.mostHashtags).map { "tag\($0)" }

  private func note(_ text: String, by author: TestSigner = stranger, tags: [String] = []) -> Event {
    author.sign(createdAt: 100, kind: 1, tags: tags.map { ["t", $0] }, content: text)
  }

  private func shown(_ posts: Event..., hashtag: String? = nil) -> [HomeMute] {
    let rules = SpamRules(known: [me.publicKey, friend.publicKey], hashtag: hashtag)
    var list = HomeMaterializer(authors: nil)
    for post in posts {
      list.learn(rules.signs(in: [post]))
      _ = list.ingest([post])
    }
    return posts.compactMap { list.post($0.id)?.mute }
  }

  /// Those in its tags and those in its text, each once, without the one the list is about.
  @Test func manyDifferentHashtagsFoldAPost() {
    let (names, most) = (Self.names, Self.names.dropLast())
    let written = names.map { "#\($0)" }.joined(separator: " ")
    #expect(shown(note(written)) == [.folded(.manyHashtags)])
    #expect(shown(note("#\(names[0])", tags: Array(names.dropFirst()))) == [.folded(.manyHashtags)])
    #expect(shown(note(most.map { "#\($0)" }.joined(separator: " "), tags: most.map { $0.uppercased() })) == [.none])
    #expect(shown(note(written), hashtag: "TAG0") == [.none])
    #expect(shown(note(written, by: me), note(written, by: friend)) == [.none, .none])
  }

  private static let offer = String(repeating: "lamps", count: SpamRules.fewestLetters / 5)
  private static let short = String(offer.dropLast())
  private static let mention = (try? NostrURI.uri(for: .npub(friend.publicKey))) ?? "none"
  private static let kana = String(repeating: "灯りが安い", count: SpamRules.fewestHanAndKana / 5)

  private static let vowels = String(repeating: "カレー安い", count: SpamRules.fewestHanAndKana / 5)

  @Test(arguments: [
    (offer, offer, true), (offer, offer.uppercased(), true), (offer, "\n" + offer.map { "\($0) " }.joined(), true),
    (offer, String(repeating: "ｌａｍｐｓ", count: offer.count / 5), true),
    (offer, "#lamps \(offer) https://www.example.com/lamps \(mention)", true),
    (offer, offer + "today", false), (short, short, false), (kana, kana, true),
    (String(kana.dropLast()), String(kana.dropLast()), false), (vowels, vowels, true),
  ])
  func theSameTextFoldsALaterPost(first: String, later: String, isRepeated: Bool) {
    #expect(
      shown(note(first), note(later, by: other)) == [.none, isRepeated ? .folded(.repeatedText) : HomeMute.none])
  }

  /// What a friend says after somebody else is whole; a copy of what they say is not.
  @Test func aFriendsPostNeverFoldsAndItsCopyDoes() {
    #expect(shown(note(Self.offer), note(Self.offer, by: friend)) == [.none, .none])
    #expect(shown(note(Self.offer, by: friend), note(Self.offer)) == [.none, .folded(.repeatedText)])
  }
}
