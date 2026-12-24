import HomeTimeline
import NostrKit
import NostrTestSupport
import Resolvers
import Testing

/// The language a timeline takes a post to be in (docs/spec.md, "Timelines"), as the device's recogniser tells it.
struct PostLanguagesTests {
  private static let author = TestSigner(label: "languages-author")
  private static let languages = PostLanguages(guesser: DeviceLanguageGuesser())

  private static let invoice = "lnbc" + String(repeating: "qpzry9x8gf2tvdw0", count: 12)

  private static let texts: [(String, Set<String>)] = [
    // Its words tell it, or its script alone.
    ("I walked along the river this morning and it was lovely", ["en"]),
    ("Ich habe heute einen neuen Weg ausprobiert", ["de"]),
    ("Сегодня хорошая погода", ["ru"]),
    ("今天天气很好，我们去公园吧", ["zh"]), ("這個軟體真的很好用", ["zh"]),
    ("コーヒー", ["ja"]), ("今日は良い天気", ["ja"]), ("東京駅前広場工事中通行止", ["ja"]),
    ("안녕하세요", ["ko"]), ("สวัสดีครับ", ["th"]),
    // Names of things in another script are no second language.
    ("Swiftで書いたclientをupdateした", ["ja"]),
    // Written in two.
    ("おはようございます！ Good morning everyone, have a nice day", ["en", "ja"]),
    // A few kana among many other letters do not make it Japanese alone.
    ("我の朋友今天带我去了一家很好吃的面馆，我们都很开心", ["ja", "zh"]),
    ("so cute ノ彡 good night", ["en", "ja"]), ("zxq vbn ノ彡 wrt plk", []),
    // Too short, no words, or a face.
    ("gm", []), ("了解", []), ("本日休業", []), ("AIは", []), ("", []), ("¯\\_(ツ)_/¯", []), ("(´・ω・`)", []),
    ("👍🎉 123", []), ("https://example.com/this-is-a-picture-of-a-river.jpg #GoodMorningEveryone", []),
    (invoice, []),
  ]

  @Test(arguments: texts)
  func aPostIsInTheLanguagesItsTextTells(text: String, expected: Set<String>) {
    let post = Self.author.sign(createdAt: 100, kind: 1, content: text)
    #expect(Self.languages.languages(of: post) == expected)
  }

  /// One letter of another script is no word of it.
  @Test func aFaceAmongWordsHidesNothing() {
    let post = Self.author.sign(
      createdAt: 100, kind: 1, content: "I have no idea what happened here ¯\\_(ツ)_/¯ but it works again")
    #expect(HomeCondition(languages: ["en"]).judge(post, languages: Self.languages) == .fits)
    #expect(HomeCondition(languages: ["ja"]).judge(post, languages: Self.languages) == .doesNotFit)
  }
}
