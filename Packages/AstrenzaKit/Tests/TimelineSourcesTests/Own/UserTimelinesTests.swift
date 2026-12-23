import Foundation
import HomeTimeline
import NostrTestSupport
import SyncCore
import Testing

@testable import TimelineSources

struct UserTimelinesTests {
  /// A later version stored a kind this one does not know: it is not shown, and nothing done here loses or moves it.
  @Test func aKindOfALaterVersionIsKeptAndNotShown() throws {
    let stored = Data(
      #"""
      {"shown":"b","timelines":[{"id":"a","kind":"media","name":"Cats","sound":{"on":true,"level":[1,2.5,null]}},
      {"id":"b","kind":"query","tags":["nostr"]},{"id":"c","kind":"links"}]}
      """#.utf8)
    var timelines = try UserTimelines(stored: stored)
    #expect(timelines.listed.map(\.id) == ["a", "c"])
    #expect(timelines.shown == nil, "it opens on Home")
    timelines.rename("a", to: " Dogs ")
    timelines.order(["c", "a"])
    timelines.add(UserTimeline(.home(.reposts), id: "d"))
    timelines.show(timelines.listed.last)
    let written = try JSONSerialization.jsonObject(with: timelines.storedForm()) as? NSDictionary
    let expected = Data(
      #"""
      {"shown":"d","timelines":[{"id":"c","kind":"links"},{"id":"b","kind":"query","tags":["nostr"]},
      {"id":"a","kind":"media","name":"Dogs","sound":{"on":true,"level":[1,2.5,null]}},{"id":"d","kind":"reposts"}]}
      """#.utf8)
    #expect(try written == JSONSerialization.jsonObject(with: expected) as? NSDictionary)
  }

  /// Words that are none, from a damaged or later version, are a kind of their own: Home itself would show for them.
  @Test func wordsAreKept() throws {
    let words = HomeCondition.words(try #require(SearchWords("two  Words")))
    var timelines = UserTimelines()
    timelines.add(UserTimeline(.home(words), id: "a"))
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.condition) == [words])
    let none = try UserTimelines(stored: Data(#"{"timelines":[{"id":"a","kind":"words","words":" "}]}"#.utf8))
    #expect(none.listed.isEmpty)
  }

  /// Without the person or the hashtag it says nothing: Home itself would show for it.
  @Test func somebodysHomeAndAHashtagAreKept() throws {
    let subjects = [TimelineSubject.home(of: TestSigner(label: "timelines-person").publicKey), .hashtag("テスト")]
    var timelines = UserTimelines()
    for subject in subjects { timelines.add(UserTimeline(.own(subject))) }
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.subject) == subjects)
    #expect(timelines.listed.allSatisfy { $0.condition == nil })
    let stored = #"{"timelines":[{"id":"a","kind":"home","person":"b"},{"id":"b","kind":"hashtag"}]}"#
    #expect(try UserTimelines(stored: Data(stored.utf8)).listed.isEmpty)
  }

  @Test func deletingTheShownOneShowsHome() throws {
    var timelines = UserTimelines()
    timelines.add(UserTimeline(.home(.media), id: "a"))
    timelines.show(timelines.listed.first)
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.shown?.id == "a")
    timelines.remove("a")
    #expect(timelines.shown == nil && timelines.listed.isEmpty)
  }
}
