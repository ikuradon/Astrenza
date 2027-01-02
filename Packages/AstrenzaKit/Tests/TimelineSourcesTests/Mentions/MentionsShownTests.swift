import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// What the user chooses for Mentions (docs/spec.md, "Mentions"): which entries it lists, and how those about one post
/// stand together. Nothing unread is lost by it, and the place stays.
@MainActor @Suite(.hangCap)
struct MentionsShownTests {
  private typealias All = MentionsTests

  private let mine = All.note(10, by: All.me)

  private func feed(_ events: [Event], _ kinds: Set<Int>) -> MentionsFeed {
    MentionsFeed(store: All.Store(events + [mine]), account: All.me.publicKey, listing: kinds)
  }

  /// A list of `events` with a screen: each row is as high as `heights` says, or 100 pt, and the first one on the screen
  /// starts `offset` from its top.
  private func list(
    _ events: [Event], of kinds: Set<Int> = MentionsShown.everything.kinds, grouping: HomeActivityGrouping = .adjacent
  ) async throws -> HomeTimelineSource {
    let source = HomeTimelineSource(mentionsOf: All.me.publicKey, grouping: grouping, host: .manual())
    let page = try await feed(events, kinds).page(below: nil)
    source.start(page.events, context: page.context, cut: false, muted: page.muted)
    source.tick(now: 1)
    return source
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  /// Only what others wrote: no reaction, no repost, neither from the store nor as they come, and the badge counts none.
  @Test func whatOthersWroteAlone() async throws {
    let replies = [
      All.note(400, by: All.bob, to: [All.me]), All.note(200, by: All.alice, to: [All.me], tags: [["q", mine.id.hex]]),
    ]
    let others = [All.reaction(500, by: All.bob, to: mine), All.repost(300, by: All.alice, of: mine)]
    let feed = feed(replies + others, MentionsShown.written.kinds)
    #expect(try await feed.page(below: nil).events == replies)
    #expect(try await feed.judged(others + replies).events == replies)
    #expect(try await feed.newCount(after: .above(second: 0), now: 1_000, cap: 100) == 2)
  }

  /// What a list leaves out does not stand between others of a row.
  @Test func whatIsLeftOutStandsBetweenNothing() async throws {
    let events = [
      All.reaction(500, by: All.bob, to: mine), All.note(400, by: All.bob, to: [All.me]),
      All.reaction(300, by: All.alice, to: mine),
    ]
    #expect(try await list(events).rowIDs == All.ids(events) + [HomeTimelineSource.gapRowID])
    #expect(try await list(events, of: [7]).rowIDs == [row(events[0]), HomeTimelineSource.gapRowID])
  }

  /// A reaction nobody saw, since the list left it out, is as new as before once it is listed, though a newer reply was
  /// seen. What both lists show is seen in both.
  @Test func whatWasLeftOutStaysNew() async throws {
    let (reaction, reply) = (All.reaction(300, by: All.bob, to: mine), All.note(400, by: All.bob, to: [All.me]))
    let (written, everything) = (MentionsShown.written.kinds, MentionsShown.everything.kinds)
    var seen = MentionsSeen.above(second: 200)
    seen = seen.seeing(TimelineCursor(reply), of: written)
    #expect(seen.oldest(of: written) == TimelineCursor(reply) && seen.oldest(of: everything) == .above(second: 200))
    func new(_ kinds: Set<Int>) async throws -> [Event] {
      try await feed([reaction, reply], kinds).newEntries(after: seen, now: 1_000, cap: 100)
    }
    #expect(try await new(written).isEmpty)
    #expect(try await new(everything) == [reaction])
    seen = seen.seeing(TimelineCursor(reply), of: everything)
    #expect(try await new(everything).isEmpty && seen == MentionsSeen(TimelineCursor(reply)))
  }

  /// The rows on the screen, by their offset from its top.
  private final class Screen: TimelineRowPlacement {
    let offsets: [TimelineRowID: CGFloat]
    init(_ offsets: [TimelineRowID: CGFloat]) { self.offsets = offsets }
    func rulerOffset(of id: TimelineRowID) -> CGFloat? { offsets[id] }
    func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { offset > -100 && offset < 300 }
  }

  /// The first row on the screen that both lists have stays where it is, whatever stands above it in the other one.
  @Test func thePlaceStaysWhenTheListIsMadeAnew() async throws {
    let replies = [700, 400, 100].map { All.note($0, by: All.bob, to: [All.me]) }
    let reactions = [800, 600, 500, 300, 200].map { All.reaction($0, by: All.alice, to: mine, "\($0)") }
    let all = try await list(replies + reactions, grouping: .each)
    let written = try await list(replies + reactions, of: MentionsShown.written.kinds)

    // Two reactions that go, and the reply under them.
    var screen = Screen([row(reactions[1]): -40, row(reactions[2]): 60, row(replies[1]): 160, row(reactions[3]): 260])
    (all.rowPlacement, all.readingAnchor) = (screen, TimelineAnchor(rowID: row(reactions[1]), offset: -40))
    #expect(all.screenEnd?.createdAt == 300)
    written.takePlace(of: all)
    #expect(written.pendingRestore == TimelineAnchor(rowID: row(replies[1]), offset: 160))

    // Back, with newer reactions above it that were not listed: they wait above.
    screen = Screen([row(replies[1]): -10, row(replies[2]): 90])
    (written.rowPlacement, written.readingAnchor) = (screen, TimelineAnchor(rowID: row(replies[1]), offset: -10))
    all.didRestore()
    all.takePlace(of: written)
    #expect(all.pendingRestore == TimelineAnchor(rowID: row(replies[1]), offset: -10))

    // Nothing on the screen is in the other list: the next older entry takes its place.
    screen = Screen([row(reactions[1]): -40, row(reactions[2]): 60])
    (all.rowPlacement, all.readingAnchor) = (screen, TimelineAnchor(rowID: row(reactions[1]), offset: -40))
    written.didRestore()
    written.takePlace(of: all)
    #expect(written.pendingRestore == TimelineAnchor(rowID: row(replies[1]), offset: 0))
  }

  /// By post a newer reaction stands in a row of its own once something is above the post's: opening the list anew puts
  /// them together, and nobody is lost.
  @Test func byPostTheRowsOfAPostAreOneWhenTheListOpens() async throws {
    let old = [
      All.note(300, by: All.bob, to: [All.me]), All.reaction(200, by: All.alice, to: mine, "🔥"),
      All.repost(100, by: All.bob, of: mine),
    ]
    let source = try await list(old, grouping: .byPost)
    #expect(source.rowIDs == [row(old[0]), row(old[1]), HomeTimelineSource.gapRowID])
    let new = All.reaction(400, by: TestSigner(label: "mentions-carol"), to: mine, "🎉")
    let batch = try await feed(old, MentionsShown.everything.kinds).judged([new])
    source.receive(batch.events, context: batch.context, muted: batch.muted)
    source.tick(now: 2)
    #expect(source.rowIDs == [row(new), row(old[0]), row(old[1]), HomeTimelineSource.gapRowID])
    source.gatherRows()
    source.jumpToNewest()
    source.tick(now: 3)
    #expect(source.rowIDs == [row(new), row(old[0]), HomeTimelineSource.gapRowID])
    let post = try #require(source.post(row(new)))
    #expect(post.crowd?.count == 3 && post.people.count == 3)
    #expect(post.signs.compactMap(\.activity?.emoji?.content) == ["🎉", "🔥"])
    #expect(post.signs.last?.activity == .repost)
  }
}
