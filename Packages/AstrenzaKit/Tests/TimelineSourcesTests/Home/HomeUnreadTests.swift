import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The pill's count (spec H7, decision 0002 "Unread badge"): posts above the newest post read are unread, posts that just
/// arrived included; the count falls as the user reads up; the pill's tap goes to the newest post and shows what waits.
@MainActor
struct HomeUnreadTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private var time = 1_000.0

  private mutating func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  /// A source and the posts it was given.
  struct Fixture {
    let source: HomeTimelineSource
    let page: [Event]
    let newer: [Event]
  }

  /// A first page of three, then three newer posts: all six rows shown, the three new ones unread.
  private mutating func sourceWithThreeNew(mutant: HomeTimelineMutant? = nil) -> Fixture {
    let page = [Fix.event(alice, 100), Fix.event(alice, 200), Fix.event(alice, 300)]
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    source.start(page, cut: false)
    tick(source)
    source.readingAnchor = TimelineAnchor(rowID: row(page[2]), offset: 0)
    let newer = [Fix.event(bob, 400), Fix.event(bob, 500), Fix.event(bob, 600)]
    source.receive(newer)
    tick(source)
    return Fixture(source: source, page: page, newer: newer)
  }

  @Test mutating func readingUpLowersTheUnreadCount() {
    let fixture = sourceWithThreeNew()
    let (source, page, newer) = (fixture.source, fixture.page, fixture.newer)
    #expect(source.unreadCount == 3)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[1]), offset: -10)
    #expect(source.unreadCount == 1)
    // Reading down again does not make a post unread.
    source.readingAnchor = TimelineAnchor(rowID: row(page[0]), offset: 0)
    #expect(source.unreadCount == 1)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[2]), offset: 0)
    #expect(source.unreadCount == 0)
  }

  /// What came while the list was behind another tab, where nothing ticks, waits as much as what the pill counts. What the
  /// account wrote itself does not, nor what was deleted again.
  @Test mutating func whatComesBehindAnotherTabIsNew() {
    let me = Fix.key(3)
    let source = HomeTimelineSource(authors: [alice, me], account: me)
    let first = Fix.event(alice, 100)
    source.start([first], cut: false)
    tick(source)
    source.readingAnchor = TimelineAnchor(rowID: row(first), offset: 0)
    source.receive([Fix.event(me, 200)])
    #expect(!source.hasNew)
    let new = Fix.event(alice, 300)
    source.receive([new])
    #expect(source.hasNew && source.unreadCount == 0)
    source.receive([Fix.event(alice, 400, kind: 5, tags: [["e", new.id.hex]])])
    #expect(!source.hasNew)
    source.receive([Fix.event(alice, 500)])
    tick(source)
    #expect(source.hasNew && source.unreadCount == 1)
    source.reachedNewest()
    #expect(!source.hasNew)
  }

  /// To the top with one tap and back with the next: the place is the same, and what was unread there is unread again.
  @Test mutating func goingBackFromTheTopBringsTheUnreadPostsBack() throws {
    let fixture = sourceWithThreeNew()
    let (source, newer) = (fixture.source, fixture.newer)
    let place = try #require(source.readingAnchor)
    source.leftForTop()
    source.jumpToNewest()
    tick(source)
    source.didRestore()
    source.readingAnchor = TimelineAnchor(rowID: row(newer[2]), offset: 0)
    #expect(source.unreadCount == 0)
    #expect(source.goBack())
    #expect(source.pendingRestore == place && source.pendingRestoreHolds)
    #expect(source.unreadCount == 3)
    #expect(!source.goBack(), "there is one place, and it was gone back to")
  }

  /// Top posts held by a momentum are unread before they show; the pill's tap ends the momentum, shows them, and asks
  /// for a jump (holding nothing) to the newest post, in the batch that shows them; every post is then read.
  @Test mutating func thePillTapJumpsToTheNewestPostAfterTheHeldPostsShow() {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    tick(source)
    let held = Fix.event(alice, 800)
    source.receive([held])
    tick(source)
    #expect(source.index(of: row(held)) == nil && source.unreadCount == 4)
    var jumps: [TimelineAnchor?] = []
    source.addApplyObserver { _ in jumps.append(source.pendingRestore) }
    source.jumpToNewest()
    #expect(!hold.decelerating, "the tap did not end the momentum")
    tick(source)
    #expect(source.rowIDs.first == row(held))
    #expect(jumps == [TimelineAnchor(rowID: row(held), offset: 0)], "the jump did not come with the batch")
    #expect(!source.pendingRestoreHolds)
    #expect(source.unreadCount == 0 && source.unread.marker == HomeOrder(createdAt: held.createdAt, id: held.id))
  }

  /// A jump with nothing to show still comes in a batch of its own.
  @Test mutating func thePillTapJumpsAtRest() {
    let fixture = sourceWithThreeNew()
    let (source, newer) = (fixture.source, fixture.newer)
    var batches = 0
    source.addApplyObserver { _ in batches += 1 }
    source.jumpToNewest()
    tick(source)
    #expect(batches == 1 && source.pendingRestore == TimelineAnchor(rowID: row(newer[2]), offset: 0))
    #expect(source.unreadCount == 0)
    tick(source)
    #expect(batches == 1)
  }

  /// A late post that waits between two shown posts goes in with the pill's jump.
  @Test mutating func thePillTapShowsTheLatePostsThatWait() {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let late = Fix.event(alice, 450)
    source.receive([late])
    tick(source)
    #expect(source.waitingLateCount == 1 && source.index(of: row(late)) == nil)
    source.jumpToNewest()
    tick(source)
    #expect(source.waitingLateCount == 0 && source.index(of: row(late)) == 2)
    #expect(source.unreadCount == 0)
  }

  /// A list that follows the newest post shows everything new, also a post that arrives after a newer one. At rest
  /// elsewhere such a post waits while its place is on screen.
  @Test(arguments: [true, false])
  mutating func aLatePostGoesInAtOnceWhereTheListFollows(follows: Bool) {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    let hold = FakeHold()
    hold.onScreen = true
    hold.isFollowing = follows
    source.growthHold = hold
    let late = Fix.event(alice, 450)
    source.receive([late])
    tick(source)
    #expect((source.index(of: row(late)) != nil) == follows)
  }

  /// A pull brings the newest posts of one relay, then older ones of another, which belong between them: all show when it
  /// ended, though the list is at its top with every place on screen.
  @Test mutating func aPullShowsTheLatePostsItBrought() async {
    let source = sourceWithThreeNew().source
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let (newest, late) = (Fix.event(alice, 900), Fix.event(bob, 850))
    let gate = AsyncGate()
    source.refreshAction = { _ in await gate.wait() }
    source.refresh()
    for post in [newest, late] {
      source.receive([post])
      tick(source)
    }
    #expect(source.index(of: row(late)) == nil)
    gate.open()
    while source.isRefreshing { await Task.yield() }
    tick(source)
    #expect(source.rowIDs.prefix(2) == [row(newest), row(late)])
  }

  /// At the top of the list by the user's action nothing is left unread, and the newest post is the position saved.
  @Test mutating func reachingTheNewestPostReadsEverything() {
    let fixture = sourceWithThreeNew()
    let source = fixture.source
    source.reachedNewest()
    #expect(source.unreadCount == 0)
    source.readingAnchor = TimelineAnchor(rowID: row(fixture.newer[2]), offset: 0)
    let newest = HomeOrder(createdAt: fixture.newer[2].createdAt, id: fixture.newer[2].id)
    #expect(source.savedPosition == HomeSavedPosition(post: newest.id, offset: 0, marker: newest))
  }

  /// The `unreadIgnoresReading` mutant: the read marker stays where the first page put it.
  @Test mutating func theMutantIgnoresReadingUp() {
    let fixture = sourceWithThreeNew(mutant: .unreadIgnoresReading)
    let (source, newer) = (fixture.source, fixture.newer)
    source.readingAnchor = TimelineAnchor(rowID: row(newer[2]), offset: 0)
    #expect(source.unreadCount == 3)
  }

  /// A restore brings the saved read marker: the posts above it are unread at relaunch.
  @Test mutating func aRestoreBringsTheReadMarker() {
    let page = (1...6).map { Fix.event(alice, Int64($0) * 100) }
    let source = HomeTimelineSource(authors: [alice])
    source.start(page, cut: false)
    let marker = HomeOrder(createdAt: page[3].createdAt, id: page[3].id)
    source.restore(
      HomeRestore(
        saved: HomeSavedPosition(post: page[1].id, offset: -5, marker: marker),
        order: HomeOrder(createdAt: page[1].createdAt, id: page[1].id)))
    tick(source)
    #expect(source.unreadCount == 2)
    source.readingAnchor = TimelineAnchor(rowID: row(page[1]), offset: -5)
    #expect(source.unreadCount == 2, "reading below the marker moved it down")
    #expect(source.savedPosition == HomeSavedPosition(post: page[1].id, offset: -5, marker: marker))
  }
}
