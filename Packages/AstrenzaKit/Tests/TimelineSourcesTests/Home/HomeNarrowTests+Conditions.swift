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

  /// Conditions nothing meets, for a while: what comes in meanwhile is not read before the user touches it, so the place
  /// is still there for the conditions before.
  @Test func aTimelineWithNothingToShowKeepsThePlace() async throws {
    let events = [0, 10, 20].map { Self.picture(Self.newest - $0) }
    let place = HomeSavedPosition(post: events[2].id, offset: -7, marker: events[1].homeOrder)
    let nothing = HomeCondition(words: SearchWords("nowhere"))
    let empty = try await List(events, condition: nothing, saved: place)
    #expect(empty.posts.isEmpty && empty.source.savedPosition == place)
    empty.source.restoredReferenceEnded(.touch)  // A pull, with nothing there to read.
    let arrived = Fix.event(Self.alice, Self.newest + 5, content: "nowhere")
    try await empty.deliver([arrived])
    #expect(empty.posts == [Self.newest + 5])
    // As the list reports what stands at its top after every change.
    empty.source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(arrived.id), offset: 0)
    #expect(empty.source.savedPosition == place)

    let back = try await List(events, saved: empty.source.savedPosition)
    #expect(
      back.source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(events[2].id), offset: -7))
    #expect(back.source.unreadCount == 1)

    empty.source.restoredReferenceEnded(.userScroll)
    #expect(empty.source.savedPosition?.post == arrived.id, "the user is there now")
  }
}
