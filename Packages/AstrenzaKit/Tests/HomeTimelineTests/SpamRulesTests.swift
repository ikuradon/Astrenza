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

  private func note(
    _ text: String, by author: TestSigner = stranger, tags: [String] = [], at time: Int64 = 100
  ) -> Event {
    author.sign(createdAt: time, kind: 1, tags: tags.map { ["t", $0] }, content: text)
  }

  private func shown(_ posts: Event..., hashtag: String? = nil) -> [HomeMute] {
    let rules = SpamRules(known: [me.publicKey, friend.publicKey], hashtags: hashtag.map { [$0] } ?? [])
    var list = HomeMaterializer(authors: nil)
    for post in posts {
      list.learn(rules.signs(in: [post]))
      _ = list.ingest([post])
    }
    return posts.compactMap { list.post($0.id)?.mute }
  }

  /// Of posts that come together.
  private func shown(together posts: [Event], _ rules: SpamRules) -> [HomeMute] {
    var list = HomeMaterializer(authors: nil)
    list.learn(rules.signs(in: posts))
    _ = list.ingest(posts)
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

  // MARK: Many posts by one person

  private static let strong = SpamRules(known: [me.publicKey, friend.publicKey], foldsManyPosts: true)
  private static let standard = SpamRules(known: [me.publicKey, friend.publicKey])

  /// As many as stay whole, each a second older than the one before, then one at `last`.
  private func posts(_ newest: Int64, last: Int64, by author: TestSigner = stranger) -> [Event] {
    ((0..<Int64(SpamRules.mostPosts)).map { newest - $0 } + [last]).map { note("post \($0)", by: author, at: $0) }
  }

  /// The authors choose the times, the ends of what a number holds included.
  @Test(arguments: [1_000_000, .max, .min + 2 * SpamRules.postsSpan])
  func oneMorePostWithin24HoursFolds(newest: Int64) {
    let (last, whole) = (newest - SpamRules.postsSpan, Array(repeating: HomeMute.none, count: SpamRules.mostPosts))
    #expect(shown(together: posts(newest, last: last), Self.strong) == whole + [.folded(.manyPosts)])
    #expect(shown(together: posts(newest, last: last - 1), Self.strong) == whole + [.none])
    #expect(shown(together: posts(newest, last: newest > 0 ? .min : .max), Self.strong) == whole + [.none])
    #expect(shown(together: posts(newest, last: last, by: friend), Self.strong) == whole + [.none])
    #expect(shown(together: posts(newest, last: last), Self.standard) == whole + [.none])
  }

  @Test func aPostFoldedForAnotherReasonDoesNotCount() {
    var posts = posts(1_000, last: 900)
    posts[1] = note("many", tags: Self.names, at: posts[1].createdAt)
    let shown = shown(together: posts, Self.strong)
    #expect(shown[1] == .folded(.manyHashtags) && shown.last == HomeMute.none)
  }

  /// Nobody could read the text without a tap otherwise.
  @Test func whatAFoldedPostSaysIsWholeInTheNextOne() {
    let often = posts(1_000, last: 900).dropLast() + [note(Self.offer, at: 900)]
    let whole = Array(repeating: HomeMute.none, count: SpamRules.mostPosts)
    let copies = [note(Self.offer, by: other, at: 800), note(Self.offer, by: me, at: 700), note(Self.offer, at: 600)]
    #expect(
      shown(together: often + copies, Self.strong) == whole + [
        .folded(.manyPosts), .none, .none, .folded(.repeatedText),
      ])
    let tagged = note(Self.offer, tags: Self.names, at: 900)
    #expect(
      shown(together: [tagged] + copies, Self.standard) == [
        .folded(.manyHashtags), .none, .none, .folded(.repeatedText),
      ])
  }

  @Test func offFoldsNothing() {
    let copies = [note(Self.offer, at: 200), note(Self.offer, by: other), note("many", tags: Self.names)]
    #expect(shown(together: copies, Self.standard) == [.none, .folded(.repeatedText), .folded(.manyHashtags)])
    #expect(shown(together: copies + posts(1_000, last: 900), .off).allSatisfy { $0 == .none })
  }
}
