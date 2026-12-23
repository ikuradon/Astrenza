import Foundation
import HomeTimeline
import Testing

@testable import TimelineSources

struct UserTimelinesTests {
  /// A later version stored a kind this one does not know: it is not shown, and nothing done here loses or moves it.
  @Test func aKindOfALaterVersionIsKeptAndNotShown() throws {
    let stored = Data(
      #"""
      {"shown":"b","timelines":[{"id":"a","kind":"media","name":"Cats","sound":{"on":true,"level":[1,2.5,null]}},
      {"id":"b","kind":"hashtag","tags":["nostr"]},{"id":"c","kind":"links"}]}
      """#.utf8)
    var timelines = try UserTimelines(stored: stored)
    #expect(timelines.listed.map(\.id) == ["a", "c"])
    #expect(timelines.shown == nil, "it opens on Home")
    timelines.rename("a", to: " Dogs ")
    timelines.order(["c", "a"])
    timelines.add(UserTimeline(.reposts, id: "d"))
    timelines.show(timelines.listed.last)
    let written = try JSONSerialization.jsonObject(with: timelines.storedForm()) as? NSDictionary
    let expected = Data(
      #"""
      {"shown":"d","timelines":[{"id":"c","kind":"links"},{"id":"b","kind":"hashtag","tags":["nostr"]},
      {"id":"a","kind":"media","name":"Dogs","sound":{"on":true,"level":[1,2.5,null]}},{"id":"d","kind":"reposts"}]}
      """#.utf8)
    #expect(try written == JSONSerialization.jsonObject(with: expected) as? NSDictionary)
  }

  /// Words that are none, from a damaged or later version, are a kind of their own: Home itself would show for them.
  @Test func wordsAreKept() throws {
    let words = HomeCondition.words(try #require(SearchWords("two  Words")))
    var timelines = UserTimelines()
    timelines.add(UserTimeline(words, id: "a"))
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.listed.map(\.condition) == [words])
    let none = try UserTimelines(stored: Data(#"{"timelines":[{"id":"a","kind":"words","words":" "}]}"#.utf8))
    #expect(none.listed.isEmpty)
  }

  @Test func deletingTheShownOneShowsHome() throws {
    var timelines = UserTimelines()
    timelines.add(UserTimeline(.media, id: "a"))
    timelines.show(timelines.listed.first)
    timelines = try UserTimelines(stored: timelines.storedForm())
    #expect(timelines.shown?.id == "a")
    timelines.remove("a")
    #expect(timelines.shown == nil && timelines.listed.isEmpty)
  }
}
