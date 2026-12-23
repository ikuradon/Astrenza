import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// Which posts a timeline with a condition shows (docs/spec.md, "Timelines").
struct HomeConditionTests {
  private static let author = TestSigner(label: "condition-author")
  private static let picture = "https://example.com/a.jpg"
  private static let page = "https://example.com/page"

  private static func note(_ text: String, _ tags: [NostrKit.Tag] = [], kind: Int = 1) -> Event {
    author.sign(createdAt: 100, kind: kind, tags: tags, content: text)
  }

  /// The post, and whether it is one of media, links and reposts.
  @Test(arguments: [
    (note("no link at all"), false, false),
    (note("look \(picture)"), true, false),
    (note("a clip https://example.com/a.MP4"), true, false),
    (note("read \(page)"), false, true),
    (note("read HTTPS://example.com/page"), false, true),
    (note("both \(picture) \(page)"), true, true),
    (note("attached", [["imeta", "url https://example.com/file", "m image/png"]]), true, false),
    (note("named https://example.com/file", [["imeta", "url https://example.com/file", "m image/png"]]), true, false),
    (note("nostr:note1invalid and a: b // c"), false, false),
    (note(picture, kind: 7), false, false),
  ])
  func aPostFitsByWhatItsRowDraws(post: Event, isMedia: Bool, isLink: Bool) {
    let expected = { (fits: Bool) in fits ? HomeCondition.Verdict.fits : .doesNotFit }
    #expect(HomeCondition.media.judge(post) == expected(isMedia))
    #expect(HomeCondition.links.judge(post) == expected(isLink))
    #expect(HomeCondition.reposts.judge(post) == .doesNotFit)
    let repost = Self.note("", [["e", post.id.hex]], kind: 6)
    #expect(HomeCondition.media.judge(repost, target: post) == expected(isMedia), "a repost counts as what it reposts")
    #expect(HomeCondition.links.judge(repost, target: post) == expected(isLink))
    #expect(HomeCondition.reposts.judge(repost, target: post) == .fits)
  }

  /// The copy a repost carries has no checked signature.
  @Test func aRepostWaitsForItsStoredPost() {
    let post = Self.note(Self.picture)
    let repost = Self.note(#"{"kind":1,"content":"\#(Self.picture)"}"#, [["e", post.id.hex]], kind: 6)
    #expect(HomeCondition.media.judge(repost) == .unknown)
    #expect(HomeCondition.reposts.judge(repost) == .fits)
    #expect(HomeCondition.media.judge(Self.note("", kind: 6)) == .doesNotFit, "it names no post")
  }

  /// As the search on this device finds them.
  @Test(arguments: [
    ("Fresh Coffee beans", true), ("coffeehouse, BEANS", true), ("beans only", false), ("", false),
  ])
  func wordsAreInTheText(text: String, fits: Bool) throws {
    let words = HomeCondition.words(try #require(SearchWords(" coffee  Beans ")))
    let post = Self.note(text, [["t", "coffee"]])
    #expect(words.judge(post) == (fits ? .fits : .doesNotFit))
    let repost = Self.note("coffee beans", [["e", post.id.hex]], kind: 6)
    #expect(words.judge(repost, target: post) == (fits ? .fits : .doesNotFit), "not the copy the repost carries")
    #expect(words.judge(repost) == .unknown)
  }
}
