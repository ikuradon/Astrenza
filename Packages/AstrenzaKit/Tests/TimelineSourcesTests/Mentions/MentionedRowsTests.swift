import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Who reacted to a post or reposted it stands in one row of Mentions (docs/spec.md, "Mentions"), from the store to the
/// shown rows. Which entries share one is `HomeActivityRowsTests`' subject.
@MainActor @Suite(.hangCap)
struct MentionedRowsTests {
  private static let me = MentionsTests.me
  static let people = (0..<4).map { TestSigner(label: "mentioned-rows-\($0)") }
  private static let end = HomeTimelineSource.gapRowID

  private let mine = MentionsTests.note(10, by: me)
  let hold = FakeHold()

  func like(_ second: Int64, _ person: Int, _ content: String = "+") -> Event {
    MentionsTests.reaction(second, by: Self.people[person], to: mine, content)
  }

  func reply(_ second: Int64) -> Event {
    MentionsTests.note(second, by: Self.people[0], to: [Self.me])
  }

  /// The list as it opens, with its frames checked for order.
  func list(_ events: [Event]) async throws -> (list: HomeTimelineSource, feed: MentionsFeed) {
    let feed = MentionsTests.feed(events + [mine])
    let list = MentionsTests.source(try await feed.page(below: nil))
    list.growthHold = hold
    _ = TimelineOrderWatch(list)
    return (list, feed)
  }

  func receive(_ events: [Event], _ list: HomeTimelineSource, _ feed: MentionsFeed, at now: Double) async throws {
    let page = try await feed.judged(events)
    list.receive(page.events, context: page.context, muted: page.muted)
    list.tick(now: now)
  }

  func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  func shown(_ row: TimelineRowID, _ list: HomeTimelineSource) -> HomePost? {
    guard case .post(let post) = list.row(row)?.content else { return nil }
    return post
  }

  /// Whether a row has the line more that several people take.
  func isSeveral(_ row: TimelineRowID, _ list: HomeTimelineSource) -> Bool {
    shown(row, list)?.crowd?.isSeveral == true
  }

  /// The people a row draws, by their number.
  func drawn(_ row: TimelineRowID, _ list: HomeTimelineSource) -> [Int] {
    shown(row, list)?.people.compactMap { person in
      Self.people.firstIndex { $0.publicKey == person.author }
    } ?? []
  }

  /// Somebody newer joins a row above the screen: it keeps its id, and its line more is declared, so that the list keeps
  /// what is being read in its place.
  @Test func somebodyWhoJoinsChangesTheRowInPlace() async throws {
    let first = like(100, 1)
    let (list, feed) = try await list([first, reply(50)])
    var batches: [TimelineApplyBatch] = []
    list.addApplyObserver { batches.append($0) }
    let ids = list.rowIDs
    try await receive([like(200, 2, "🔥")], list, feed, at: 2)
    #expect(list.rowIDs == ids)
    #expect(drawn(row(first), list) == [2, 1])
    #expect(batches.last?.heightChanges[row(first)] == .some(nil))
    try await receive([like(300, 3)], list, feed, at: 3)
    #expect(drawn(row(first), list) == [3, 2, 1])
    #expect(batches.last?.updatedIDs == [row(first)])
    #expect(batches.last?.heightChanges.isEmpty == true, "the third draws in the room of the second")
  }

  /// While the list decelerates the row draws who joined at the height it has, and what lands below it goes where it
  /// belongs.
  @Test func aLineMoreWaitsForTheEndOfAMomentum() async throws {
    let first = like(100, 1)
    let (list, feed) = try await list([first, reply(50)])
    hold.decelerating = true
    list.tick(now: 2)
    try await receive([like(200, 2)], list, feed, at: 3)
    #expect(drawn(row(first), list) == [2, 1])
    #expect(!isSeveral(row(first), list))
    let late = reply(150)
    try await receive([late], list, feed, at: 4)
    hold.decelerating = false
    list.tick(now: 5)
    #expect(isSeveral(row(first), list))
    list.showWaitingChanges()
    list.tick(now: 6)
    #expect(list.rowIDs == [row(first), row(late), row(reply(50)), Self.end])
  }

  /// What comes late between two of a row waits while its place is on screen, and stands below the row then.
  @Test func aLateOneWaitsAndStandsBelowTheRow() async throws {
    let newest = like(300, 1)
    let (list, feed) = try await list([newest, like(100, 2), reply(50)])
    hold.onScreen = true
    let late = reply(200)
    try await receive([late], list, feed, at: 2)
    #expect(list.waitingLateCount == 1)
    #expect(list.rowIDs == [row(newest), row(reply(50)), Self.end])
    list.showWaitingChanges()
    list.tick(now: 3)
    #expect(list.rowIDs == [row(newest), row(late), row(reply(50)), Self.end])
    #expect(drawn(row(newest), list) == [1, 2])
  }

  /// A reaction that was taken back leaves its row, which goes with the last one.
  @Test func aReactionTakenBackLeavesItsRow() async throws {
    let (newest, other) = (like(300, 1), like(200, 2))
    let (list, feed) = try await list([newest, other, reply(50)])
    func takeBack(_ event: Event, by person: Int, at now: Double) async throws {
      let deletion = Self.people[person].sign(createdAt: 400, kind: 5, tags: [["e", event.id.hex]], content: "")
      try await receive([deletion], list, feed, at: now)
    }
    try await takeBack(newest, by: 1, at: 2)
    #expect(drawn(row(newest), list) == [2])
    #expect(!isSeveral(row(newest), list))
    // It would be the newest without the one that went: the list, being read, does not move for it.
    hold.onScreen = true
    try await receive([reply(250)], list, feed, at: 3)
    #expect(list.rowIDs == [row(newest), row(reply(50)), Self.end])
    #expect(list.waitingLateCount == 1)
    hold.onScreen = false
    list.tick(now: 4)
    try await takeBack(other, by: 2, at: 5)
    #expect(list.rowIDs == [row(reply(250)), row(reply(50)), Self.end])
    let new = like(260, 3)
    try await receive([new], list, feed, at: 6)
    #expect(list.rowIDs.first == row(new), "nothing holds the place any more")
  }

  /// Somebody muted while the row shows is not drawn or counted at once, at the height the row has; the pull takes the
  /// line away, and a row without anybody else.
  @Test func theMutedLeaveTheirRows() async throws {
    let (newest, own) = (like(300, 1), MentionsTests.repost(100, by: Self.people[1], of: mine))
    let (list, feed) = try await list([newest, like(200, 2), own])
    list.mutes.judge = { try? await feed.judge($0) }
    hold.onScreen = true
    var layouts = [try #require(shown(row(newest), list)).rowLayout { _ in true }]
    list.setMutes(MentionsTests.rules(MuteItem(kind: .person, value: Self.people[1].publicKey.hex)))
    await list.mutes.judging?.value
    list.tick(now: 2)
    #expect(drawn(row(newest), list) == [2])
    #expect(shown(row(newest), list)?.crowd?.count == 1)
    #expect(shown(row(own), list)?.mute == .dimmed)
    layouts.append(try #require(shown(row(newest), list)).rowLayout { _ in true })
    #expect(layouts[0] == layouts[1])
    list.refresh()
    list.tick(now: 3)
    #expect(list.rowIDs == [row(newest), Self.end])
    #expect(!isSeveral(row(newest), list))
  }

  /// Whoever joins a row takes its card as the reader left it, and the row is drawn with it whoever is the newest.
  @Test func theCardStaysRevealed() async throws {
    let covered = Self.me.sign(
      createdAt: 20, kind: 1, tags: [["content-warning", "spoiler"]], content: "the end")
    func like(_ second: Int64, _ person: Int) -> Event {
      MentionsTests.reaction(second, by: Self.people[person], to: covered)
    }
    let first = like(100, 1)
    let feed = MentionsTests.feed([covered, first])
    let list = MentionsTests.source(try await feed.page(below: nil))
    list.perform(.revealQuote(first.id))
    try await receive([like(200, 2)], list, feed, at: 2)
    #expect(shown(row(first), list)?.author == Self.people[2].publicKey)
    #expect(shown(row(first), list)?.card?.revealed == true)
  }

  /// What was seen is the newest one the row draws, whoever it is named after, and not one it has still to draw: with the
  /// card that comes while the list decelerates, the row waits whole.
  @Test func theNewestOneDrawnWasSeen() async throws {
    let first = like(100, 1)
    let store = MentionsTests.Store([first])
    let feed = MentionsFeed(store: store, account: Self.me.publicKey)
    let list = MentionsTests.source(try await feed.page(below: nil))
    list.growthHold = hold
    let placement = EverythingShown()
    list.rowPlacement = placement
    var heard: [EventID?] = []
    list.profile?.actions = { if case .showsNewest(let order) = $0 { heard.append(order?.id) } }
    list.tick(now: 2)
    hold.decelerating = true
    list.tick(now: 3)
    let second = like(200, 2)
    store.add([mine, second])
    try await receive([mine, second], list, feed, at: 4)
    #expect(heard == [first.id])
    hold.decelerating = false
    list.tick(now: 5)
    list.tick(now: 6)
    #expect(heard == [first.id, second.id])
  }

  /// A pull that brought somebody into a row that stands found something new; older ones that the end of the list loaded
  /// into the last row meanwhile are no news.
  @Test(arguments: [(200, false), (150, false), (30, true), (0, true)] as [(Int64, Bool)])
  func aPullThatFillsARowFoundSomething(second: Int64, isNothingNew: Bool) async throws {
    let first = like(170, 1)
    let (list, feed) = try await list([first, like(140, 0), reply(100), like(50, 2)])
    list.refreshAction = { [self] round in
      if second > 0, let page = try? await feed.judged([like(second, 3)]) {
        list.receive(page.events, context: page.context, muted: page.muted)
      }
      round.hear(.answered)
    }
    list.refresh()
    await list.refreshTask?.value
    list.tick(now: 2)
    list.tick(now: 3)
    #expect(list.rowIDs.count == 4)
    #expect(list.pulls?.said == (isNothingNew ? .nothingNew : nil))
  }

  /// A page that only fills the last row is no end: older ones go on loading, as after a page without a row.
  @Test func aPageThatOnlyFillsARowIsNoEnd() async throws {
    let first = like(100, 1)
    let (list, feed) = try await list([first])
    hold.distance = 0
    var loads = 0
    list.profile?.actions = { if case .loadOlder = $0 { loads += 1 } }
    list.setEnd(.more)
    list.tick(now: 2)
    #expect(loads == 1)
    try await receive([like(90, 2), like(80, 3)], list, feed, at: 3)
    list.setEnd(.more)
    list.tick(now: 4)
    #expect(list.rowIDs == [row(first), Self.end])
    #expect(drawn(row(first), list) == [1, 2, 3])
    #expect(loads == 2)
  }

  private final class EverythingShown: TimelineRowPlacement {
    func rulerOffset(of id: TimelineRowID) -> CGFloat? { 0 }
    func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { true }
  }
}
