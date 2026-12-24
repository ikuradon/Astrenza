import NostrKit
import NostrTestSupport
import Synchronization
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
    #expect(Self.judge(.media, post) == expected(isMedia))
    #expect(Self.judge(.links, post) == expected(isLink))
    #expect(Self.judge(.reposts, post) == .doesNotFit)
    let repost = Self.note("", [["e", post.id.hex]], kind: 6)
    #expect(Self.judge(.media, repost, target: post) == expected(isMedia), "a repost counts as what it reposts")
    #expect(Self.judge(.links, repost, target: post) == expected(isLink))
    #expect(Self.judge(.reposts, repost, target: post) == .fits)
  }

  private static func judge(_ sort: HomeCondition.Sort, _ event: Event, target: Event? = nil) -> HomeCondition.Verdict {
    HomeCondition(sort).judge(event, target: target, languages: PostLanguages())
  }

  /// The copy a repost carries has no checked signature.
  @Test func aRepostWaitsForItsStoredPost() {
    let post = Self.note(Self.picture)
    let repost = Self.note(#"{"kind":1,"content":"\#(Self.picture)"}"#, [["e", post.id.hex]], kind: 6)
    #expect(Self.judge(.media, repost) == .unknown)
    #expect(Self.judge(.reposts, repost) == .fits)
    #expect(Self.judge(.media, Self.note("", kind: 6)) == .doesNotFit, "it names no post")
  }

  /// All that is asked must hold, and a repost counts as what it reposts. Words are found as the search on this device
  /// finds them.
  @Test(arguments: [
    ("Fresh Coffee beans \(picture)", true), ("coffeehouse, BEANS \(picture)", true), ("coffee beans", false),
    ("beans only \(picture)", false), ("coffee beans, no Milk \(picture)", false),
    ("coffee beans with sugar \(picture)", false),
    ("コーヒー豆 coffee beans \(picture)", false), (picture, false),
  ])
  func aPostFitsWhenAllOfItHolds(text: String, fits: Bool) {
    var condition = HomeCondition(
      .media, words: SearchWords(" coffee  Beans "), without: SearchWords("milk SUGAR"), languages: ["en"])
    let languages = PostLanguages()
    let post = Self.note(text, [["t", "coffee"]])
    let expected = fits ? HomeCondition.Verdict.fits : .doesNotFit
    #expect(condition.judge(post, languages: languages) == expected)
    let repost = Self.note("coffee beans \(Self.picture)", [["e", post.id.hex]], kind: 6)
    #expect(condition.judge(repost, target: post, languages: languages) == expected, "not the copy the repost carries")
    #expect(condition.judge(repost, languages: languages) == .unknown)
    condition.sort = .reposts
    #expect(condition.judge(post, languages: languages) == .doesNotFit)
    #expect(condition.judge(repost, languages: languages) == .unknown, "what it reposts has to have the words too")
  }

  /// A word that is left out is found as a muted one is: not inside a longer word where words stand apart.
  @Test(arguments: [
    ("AI", "they said it again", true), ("AI", "is this ai?", false), ("AI", "生成AIは便利", false),
    ("猫", "黒猫がいる", false), ("カフェ", "ﾈｺｶﾌｪで休む", false), ("커피", "커피를 마신다", false),
    ("no milk", "milky and nothing", true), ("no milk", "just milk", false),
  ])
  func aWordLeftOutIsFoundAsAMutedOneIs(without: String, text: String, fits: Bool) {
    let condition = HomeCondition(without: SearchWords(without))
    #expect(condition.judge(Self.note(text), languages: PostLanguages()) == (fits ? .fits : .doesNotFit))
  }

  /// Of a text that is too long the end does not count. The word it cuts through would be another one.
  @Test func aWordCutByTheEndIsNotLookedFor() {
    let long = String(repeating: "word ", count: 51) + "a-word-that-is-cut"
    let condition = HomeCondition(without: SearchWords(long))
    #expect(condition.judge(Self.note("a post"), languages: PostLanguages()) == .fits)
    #expect(condition.judge(Self.note("a word"), languages: PostLanguages()) == .doesNotFit)
  }

  // MARK: Languages

  /// Says that every text is English, and counts how often it is asked.
  private final class Guesser: LanguageGuesser {
    let asked = Mutex<[String]>([])
    func guess(_ text: String) -> (language: String, confidence: Double)? {
      asked.withLock { $0.append(text) }
      return ("en", 0.95)
    }
  }

  @Test func aPostIsJudgedOnceAndWithoutWhatItsAuthorDidNotWrite() throws {
    let guesser = Guesser()
    let languages = PostLanguages(guesser: guesser)
    let key = Self.author.publicKey
    let mention = try NostrURI.uri(for: .npub(key))
    let post = Self.note(
      "Good morning \(mention) 🌅 #sunrise to everyone \(Self.page) \(String(repeating: "a1", count: 40))")
    let condition = HomeCondition(languages: ["ja"])
    for _ in 0..<2 { #expect(condition.judge(post, languages: languages) == .doesNotFit) }
    #expect(guesser.asked.withLock { $0.map { $0.split(separator: " ") } } == [["Good", "morning", "to", "everyone"]])
  }
}
