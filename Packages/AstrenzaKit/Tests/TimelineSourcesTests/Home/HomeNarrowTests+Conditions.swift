import HomeTimeline
import NostrKit
import Testing

@testable import TimelineSources

private typealias Fix = HomeFixtures

/// Several conditions at once, and others than before.
extension HomeNarrowTests {
  /// Conditions together, over somebody's Home or a hashtag as over Home: the pill counts what fits all of them.
  @Test(arguments: [nil, "nostr"]) func thePillCountsOnlyWhatFitsAllConditions(hashtag: String?) async throws {
    let author = hashtag == nil ? Self.alice : Self.stranger
    let post = { (second: Int64, text: String) in
      Fix.event(author, second, tags: [["t", "nostr"]], content: "\(text) \(second)")
    }
    let condition = HomeCondition(
      words: SearchWords("コーヒー"), without: SearchWords("ミルク"), languages: ["ja"])
    let list = try await List(
      [post(Self.newest, "コーヒー"), post(Self.newest - 10, "お茶")], condition: condition, hashtag: hashtag)
    #expect(list.posts == [Self.newest])
    try await list.deliver([
      post(Self.newest + 1, "コーヒーとミルク"), post(Self.newest + 2, "コーヒーを飲む"), post(Self.newest + 3, "お茶を飲む"),
    ])
    #expect(list.posts == [Self.newest + 2, Self.newest])
    #expect(list.source.unreadCount == 1)
  }

  /// The post it was left at does not fit any more: it opens at the next older one that does.
  @Test func itOpensNearThePlaceThatDoesNotFitAnyMore() async throws {
    let saved = Self.text(Self.newest - 50)
    let events = [saved] + [0, 40, 60, 70].map { Self.picture(Self.newest - $0) }
    let place = HomeSavedPosition(post: saved.id, offset: -7, marker: Self.picture(Self.newest - 40).homeOrder)
    let list = try await List(events, saved: place)
    #expect(list.posts == [0, 40, 60, 70].map { Self.newest - $0 })
    let next = HomeTimelineSource.rowID(Self.picture(Self.newest - 60).id)
    #expect(list.source.pendingRestore == TimelineAnchor(rowID: next, offset: 0))
    #expect(list.source.unreadCount == 1, "what was read stays read")
  }
}
