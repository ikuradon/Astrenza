import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore
import Testing

@testable import TimelineSources

struct UserTimelinesTests {
  /// A later version stored a kind or a condition this one does not know: it is not shown, as it would show what it is
  /// meant to leave out, and nothing done here loses or moves it.
  @Test func whatALaterVersionStoredIsKeptAndNotShown() throws {
    let stored = Data(
      #"""
      {"shown":"b","timelines":[{"id":"a","kind":"posts","of":"home","shows":"media","name":"Cats"},
      {"id":"b","kind":"query","tags":["nostr"]},
      {"id":"e","kind":"posts","of":"home","shows":"media","quiet":{"on":true,"level":[1,2.5,null]}},
      {"id":"c","kind":"posts","of":"home","shows":"links"}]}
      """#.utf8)
    var timelines = try UserTimelines(stored: stored)
    #expect(timelines.listed.map(\.id) == ["a", "c"])
    #expect(timelines.shown == nil, "it opens on Home")
    timelines.rename("a", to: " Dogs ")
    timelines.order(["c", "a"])
    timelines.add(UserTimeline(.home(HomeCondition(.reposts)), id: "d"))
    timelines.show(timelines.listed.last)
    let written = try JSONSerialization.jsonObject(with: timelines.storedForm()) as? NSDictionary
    let expected = Data(
      #"""
      {"shown":"d","timelines":[{"id":"c","kind":"posts","of":"home","shows":"links"},
      {"id":"b","kind":"query","tags":["nostr"]},
      {"id":"e","kind":"posts","of":"home","shows":"media","quiet":{"on":true,"level":[1,2.5,null]}},
      {"id":"a","kind":"posts","of":"home","shows":"media","name":"Dogs"},
      {"id":"d","kind":"posts","of":"home","shows":"reposts"}]}
      """#.utf8)
    #expect(try written == JSONSerialization.jsonObject(with: expected) as? NSDictionary)
  }

  /// The form of the version before conditions could be combined: every timeline goes on as it was, at its place and
  /// under its name, and is stored in today's form with the next change.
  @Test func timelinesOfTheVersionBeforeStayAsTheyAre() throws {
    let person = TestSigner(label: "timelines-person").publicKey
    let stored = """
      {"shown":"d","timelines":[{"id":"a","kind":"media","name":"Cats"},{"id":"b","kind":"links"},
      {"id":"c","kind":"reposts"},{"id":"d","kind":"words","words":"two Words"},
      {"id":"e","kind":"home","person":"\(person.hex)"},{"id":"f","kind":"hashtag","hashtag":"テスト"}]}
      """
    let words = HomeCondition(words: SearchWords("two Words"))
    var timelines = try UserTimelines(stored: Data(stored.utf8))
    for _ in 0..<2 {
      #expect(
        timelines.listed.map(\.contents) == [
          .home(HomeCondition(.media)), .home(HomeCondition(.links)), .home(HomeCondition(.reposts)), .home(words),
          .own(.home(of: person)), .own(.hashtag("テスト")),
        ])
      #expect(timelines.listed.map(\.place) == ["a", "b", "c", "d", "e", "f"].map { "timeline-\($0)" })
      #expect(timelines.listed.map(\.name) == ["Cats", "", "", "", "", ""] && timelines.shown?.id == "d")
      timelines = try UserTimelines(stored: timelines.storedForm())
    }
  }

  /// The source, the place and the name stay. Without a condition it would be Home itself.
  @Test func theConditionsOfATimelineCanBeChanged() throws {
    let all = HomeCondition(
      .media, words: SearchWords("one two"), without: SearchWords("three"), languages: ["ja", "en"])
    var timelines = UserTimelines()
    timelines.add(UserTimeline(.home(HomeCondition(.links)), id: "a"))
    timelines.add(UserTimeline(.own(.hashtag("nostr"), HomeCondition(.links)), id: "b"))
    timelines.rename("a", to: "Mine")
    func change(to condition: HomeCondition) {
      for timeline in timelines.listed {
        timelines.change(timeline.id, to: .init(subject: timeline.subject, condition: condition))
      }
    }
    change(to: all)
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.contents) == [.home(all), .own(.hashtag("nostr"), all)])
    #expect(timelines.listed.first?.name == "Mine")
    change(to: HomeCondition())
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.contents) == [.home(all), .own(.hashtag("nostr"))])
  }

  static let list = EventCoordinate(
    kind: 30_000, pubkey: TestSigner(label: "timelines-person").publicKey, identifier: "a:list")

  /// Every source comes back as it was stored, one hashtag in the form the versions before read.
  @Test func aTimelineOfAListOrAFilterIsStored() throws {
    let relay = RelayURL("wss://relay.example.com")
    let tagged = Filter(
      authors: [Self.list.pubkey], kinds: [1], tagValues: ["t": ["cats"], "p": [Self.list.pubkey.hex]])
    let subjects: [TimelineSubject] = [
      .hashtags(["cats", "dogs"]), .list(Self.list, hints: [relay]), .list(Self.list),
      .filter(try #require(PostFilter(relays: [relay]))), .filter(try #require(PostFilter(posts: tagged))),
      .hashtag("cats"),
      .filter(
        try #require(PostFilter(relays: [relay], posts: Filter(kinds: [1], search: #"cats "two words" -dogs lang:en"#)))
      ),
    ]
    var timelines = UserTimelines()
    for subject in subjects { timelines.add(UserTimeline(.own(subject, HomeCondition(.media)))) }
    let stored = try timelines.storedForm()
    #expect(try UserTimelines(stored: stored).listed.map(\.subject) == subjects)
    #expect(try #require(String(bytes: stored, encoding: .utf8)).contains(#""hashtag":"cats""#))
  }

  /// Other hashtags, relays or conditions leave the timeline at its place. Whose list it is does not change: that is
  /// another timeline.
  @Test func hashtagsAndFiltersCanBeChanged() throws {
    let relays = ["a", "b"].map { RelayURL("wss://\($0).example.com") }
    let filters = try relays.map { TimelineSubject.filter(try #require(PostFilter(relays: [$0]))) }
    var timelines = UserTimelines()
    for (id, subject) in [("a", .hashtag("cats")), ("b", filters[0]), ("c", TimelineSubject.list(Self.list))] {
      timelines.add(UserTimeline(.own(subject), id: id))
    }
    timelines.change("a", to: .own(.hashtags(["cats", "dogs"])))
    timelines.change("b", to: .own(filters[1]))
    timelines.change("c", to: .own(filters[1]))
    #expect(timelines.listed.map(\.subject) == [.hashtags(["cats", "dogs"]), filters[1], .list(Self.list)])
    #expect(timelines.listed.map(\.id) == ["a", "b", "c"])
  }

  /// A part that cannot be read, from a damaged or later version, is not passed over: more would show than it is for,
  /// up to Home itself.
  @Test(arguments: [
    #""of":"home""#, #""of":"home","words":" ""#, #""of":"hashtag","hashtag":"a","words":" ""#,
    #""of":"hashtag","hashtag":"a","without":1"#, #""of":"hashtag","hashtag":"a","shows":"polls""#,
    #""of":"hashtag","hashtag":"a","languages":"ja""#, #""of":"hashtag""#, #""of":"person","person":"b""#,
    #""of":"list","shows":"media""#, #""of":"list","list":"3:b:c""#, #""of":"hashtag","hashtags":["a",1]"#,
    #""of":"filter","filter":{"kinds":[1]}"#, ##""of":"filter","relays":["a"],"filter":{"kinds":[1],"#t":["a"]}"##,
    #""of":"filter","relays":["wss://relay.example.com"],"filter":{"kinds":[1],"near":["a"]}"#,
    #""of":"hashtag","hashtag":"a","without":"\#(String(repeating: "word ", count: 51))and more""#,
  ])
  func aTimelineThatCannotBeReadIsNotShown(fields: String) throws {
    let stored = #"{"timelines":[{"id":"a","kind":"posts",\#(fields)}]}"#
    #expect(try UserTimelines(stored: Data(stored.utf8)).listed.isEmpty)
  }

  @Test func deletingTheShownOneShowsHome() throws {
    var timelines = UserTimelines()
    timelines.add(UserTimeline(.home(HomeCondition(.media)), id: "a"))
    timelines.show(timelines.listed.first)
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.shown?.id == "a")
    timelines.remove("a")
    #expect(timelines.shown == nil && timelines.listed.isEmpty)
  }
}
