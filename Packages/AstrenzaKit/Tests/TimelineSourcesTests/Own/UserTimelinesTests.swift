import Foundation
import HomeTimeline
import NostrTestSupport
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
    for id in ["a", "b"] { timelines.change(id, to: all) }
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.contents) == [.home(all), .own(.hashtag("nostr"), all)])
    #expect(timelines.listed.first?.name == "Mine")
    for id in ["a", "b"] { timelines.change(id, to: HomeCondition()) }
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.contents) == [.home(all), .own(.hashtag("nostr"))])
  }

  /// A part that cannot be read, from a damaged or later version, is not passed over: more would show than it is for,
  /// up to Home itself.
  @Test(arguments: [
    #""of":"home""#, #""of":"home","words":" ""#, #""of":"hashtag","hashtag":"a","words":" ""#,
    #""of":"hashtag","hashtag":"a","without":1"#, #""of":"hashtag","hashtag":"a","shows":"polls""#,
    #""of":"hashtag","hashtag":"a","languages":"ja""#, #""of":"hashtag""#, #""of":"person","person":"b""#,
    #""of":"list","shows":"media""#,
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
