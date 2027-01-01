import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The home source applies what the materializer produces under the timeline's rules (decision 0002, M2b-6b): top
/// inserts held during a momentum and counted, late inserts and removals under R11, appends at once, and resolves
/// that change no height (those that do: `HomeTimelineSourceGrowthTests`).
@MainActor @Suite(.hangCap)
struct HomeTimelineSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private func makeSource(_ page: [Event], cut: Bool = false) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: cut)
    recorder.tick(source)
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  @Test func theFirstPageAppliesInOrderWithTheGapRowWhenCut() {
    let page = [Fix.event(alice, 100), Fix.event(bob, 300), Fix.event(alice, 200)]
    let (source, recorder) = makeSource(page, cut: true)
    #expect(source.rowIDs == ids([page[1], page[2], page[0]]) + [HomeTimelineSource.gapRowID])
    #expect(recorder.batches.count == 1)
    #expect(source.unreadCount == 0)
  }

  @Test func aTopInsertIsCountedAndHeldDuringAMomentum() {
    let (source, recorder) = makeSource([Fix.event(alice, 100)])
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let newer = [Fix.event(bob, 300), Fix.event(alice, 200)]
    source.receive(newer)
    recorder.tick(source)
    #expect(source.unreadCount == 2)
    #expect(source.rowIDs.count == 1)
    #expect(source.changes.heldCount == 1)
    hold.decelerating = false
    let before = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == before + 1)
    #expect(recorder.batches.last?.insertedIDs.count == 2)
    #expect(source.rowIDs == ids(newer) + ids([Fix.event(alice, 100)]))
  }

  @Test func aLateInsertWaitsWhileItsPositionIsOnScreenAndLandsInOrder() {
    let shown = [Fix.event(alice, 300), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(shown)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let late = [Fix.event(bob, 200), Fix.event(bob, 250)]
    source.receive([late[0]])
    recorder.tick(source)
    source.receive([late[1]])
    recorder.tick(source)
    #expect(source.waitingLateCount == 2)
    #expect(source.rowIDs == ids(shown))
    #expect(source.changes.waitingLate.map(\.position) == [.below(ids(shown)[0]), .below(ids(shown)[0])])
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.waitingLateCount == 0)
    #expect(source.rowIDs == ids([shown[0], late[1], late[0], shown[1]]))
  }

  @Test func aDeletionRemovesAShownPostUnderR11AndDropsAWaitingOne() {
    let shown = [Fix.event(alice, 300), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(shown)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let late = Fix.event(bob, 200)
    source.receive([late])
    recorder.tick(source)
    // Bob's deletion of Alice's post does nothing; Alice's removes it, Bob's removes his waiting post.
    source.receive([Fix.deletion(bob, 400, of: [shown[0].id])])
    recorder.tick(source)
    #expect(source.waitingLateCount == 1)
    source.receive([Fix.deletion(alice, 400, of: [shown[0].id]), Fix.deletion(bob, 401, of: [late.id])])
    recorder.tick(source)
    #expect(source.waitingLateCount == 1)
    #expect(source.changes.waitingLate.map(\.position) == [.row(ids(shown)[0])])
    #expect(source.rowIDs == ids(shown))
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.rowIDs == ids([shown[1]]))
    #expect(recorder.batches.last?.removedIDs == ids([shown[0]]))
    #expect(recorder.batches.allSatisfy { !$0.insertedIDs.contains(HomeTimelineSource.rowID(late.id)) })
  }

  /// Scenario A: the newest post's removal waits on screen; a post landing between it and the next post waits too
  /// (R11) and is not counted, instead of moving the rows below the removed one at once.
  @Test func aPostNextToTheWaitingRemovalOfTheNewestPostWaits() {
    let shown = [Fix.event(alice, 300), Fix.event(alice, 200), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(shown)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.receive([Fix.deletion(alice, 400, of: [shown[0].id])])
    recorder.tick(source)
    let between = Fix.event(bob, 250)
    source.receive([between])
    recorder.tick(source)
    #expect(source.rowIDs == ids(shown))
    #expect(source.waitingLateCount == 2)
    #expect(source.unreadCount == 0)
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.rowIDs == ids([between, shown[1], shown[2]]))
  }

  /// Scenario B: the oldest post's removal waits on screen during a momentum; a post landing between it and the post
  /// above waits too, instead of being appended mid-list during the momentum.
  @Test func aPostNextToTheWaitingRemovalOfTheOldestPostWaitsDuringAMomentum() {
    let shown = [Fix.event(alice, 400), Fix.event(alice, 300), Fix.event(alice, 200), Fix.event(alice, 100)]
    let (source, recorder) = makeSource(shown)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.receive([Fix.deletion(alice, 500, of: [shown[3].id])])
    recorder.tick(source)
    hold.decelerating = true
    recorder.tick(source)
    let between = Fix.event(bob, 150)
    source.receive([between])
    recorder.tick(source)
    #expect(source.rowIDs == ids(shown))
    #expect(recorder.batches.allSatisfy { !$0.insertedIDs.contains(HomeTimelineSource.rowID(between.id)) })
    hold.decelerating = false
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.rowIDs == ids([shown[0], shown[1], shown[2], between]))
  }

  @Test func aDeletionOfAHeldTopPostLeavesItOut() {
    let (source, recorder) = makeSource([Fix.event(alice, 100)])
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let newer = [Fix.event(bob, 300), Fix.event(alice, 200)]
    source.receive(newer)
    recorder.tick(source)
    #expect(source.unreadCount == 2)
    source.receive([Fix.deletion(bob, 500, of: [newer[0].id])])
    recorder.tick(source)
    #expect(source.unreadCount == 1)
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs == ids([newer[1], Fix.event(alice, 100)]))
    #expect(source.unreadCount == 1)
  }

  /// A held top post whose deletion arrives in the tick that releases the hold is never shown: the unread count leaves it out.
  @Test func aDeletionInTheReleasingTickLeavesAHeldPostUncounted() {
    let (source, recorder) = makeSource([Fix.event(alice, 100)])
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let newer = Fix.event(bob, 300)
    source.receive([newer])
    recorder.tick(source)
    #expect(source.unreadCount == 1)
    hold.decelerating = false
    source.receive([Fix.deletion(bob, 500, of: [newer.id])])
    recorder.tick(source)
    #expect(source.rowIDs == ids([Fix.event(alice, 100)]))
    #expect(source.unreadCount == 0)
  }

  /// A post and its deletion received before one tick: the post never shows and is not counted.
  @Test func aPostDeletedBeforeItsTickIsNotCounted() {
    let (source, recorder) = makeSource([Fix.event(alice, 100)])
    let newer = Fix.event(bob, 300)
    source.receive([newer])
    source.receive([Fix.deletion(bob, 500, of: [newer.id])])
    recorder.tick(source)
    #expect(source.rowIDs == ids([Fix.event(alice, 100)]))
    #expect(source.unreadCount == 0)
    // A shown new post deleted later leaves the count once its row is removed: what is counted is what can be read.
    let shown = Fix.event(bob, 400)
    source.receive([shown])
    recorder.tick(source)
    #expect(source.unreadCount == 1)
    source.receive([Fix.deletion(bob, 600, of: [shown.id])])
    recorder.tick(source)
    #expect(source.index(of: HomeTimelineSource.rowID(shown.id)) == nil)
    #expect(source.unreadCount == 0)
  }

  /// Once the removal of the newest post has applied, a later post above every shown row is a top insert again
  /// (counted as unread), not a late insert next to a row that is gone.
  @Test func theNewestBoundRecoversOnceItsRemovalApplied() {
    let shown = [Fix.event(alice, 300), Fix.event(alice, 200)]
    let (source, recorder) = makeSource(shown)
    let future = Fix.event(bob, 10_000)
    source.receive([future])
    recorder.tick(source)
    source.receive([Fix.deletion(bob, 10_001, of: [future.id])])
    recorder.tick(source)
    #expect(source.rowIDs == ids(shown))
    let next = Fix.event(bob, 400)
    source.receive([next])
    recorder.tick(source)
    #expect(source.rowIDs == ids([next] + shown))
    #expect(source.unreadCount == 1)
    #expect(!source.lateInsertedIDs.contains(HomeTimelineSource.rowID(next.id)))
  }

  @Test func aProfileIsAContentOnlyResolve() {
    let post = Fix.event(alice, 100)
    let (source, recorder) = makeSource([post])
    source.receive([Fix.profile(alice, 50, name: "Alice")])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs == Set(ids([post])))
    #expect(batch?.heightChanges.isEmpty == true)
    #expect(batch?.changesLayout == false)
    guard case .post(let shown)? = source.row(ids([post])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(shown.profile?.name == "Alice")
  }

  @Test func olderPostsAreAppendedAtOnceEvenDuringAMomentum() {
    let (source, recorder) = makeSource([Fix.event(alice, 300)])
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive([Fix.event(bob, 100)])
    recorder.tick(source)
    #expect(source.rowIDs == ids([Fix.event(alice, 300), Fix.event(bob, 100)]))
    #expect(source.unreadCount == 0)
  }

  @Test func refreshKeepsRefreshingUntilItsFetchReturns() async {
    let (source, _) = makeSource([Fix.event(alice, 100)])
    let gate = AsyncGate()
    source.refreshAction = { _ in await gate.wait() }
    source.refresh()
    #expect(source.isRefreshing)
    await Task.yield()
    #expect(source.isRefreshing)
    gate.open()
    while source.isRefreshing { await Task.yield() }
    #expect(!source.isRefreshing)
  }

  /// The model reads the sync's mobile data mode before it attaches the resolvers: they must hear it before the rows'
  /// first window, or they start that window's media and previews on mobile data.
  @Test func resolversAttachedAfterMobileDataModeHearItBeforeTheFirstWindow() {
    let post = Fix.event(alice, 100)
    let (source, recorder) = makeSource([post])
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: ids([post]), ahead: [])
    source.growthHold = hold
    source.setMobileData(true)
    let feed = RecordingResolverFeed()
    source.resolverFeed = feed
    recorder.tick(source)
    #expect(feed.inputs == [.mobileData(true), .window(visible: [.profile(alice)], ahead: [])])
  }
}

extension HomeTimelineSourceTests {
  /// Decision 0002, "Resolvers", by-id reads: the window asks for the notes its cards lack, by id, with the hints of
  /// the rows that reference each note beside the jobs, merged in the rows' order. A card that shows its note asks for
  /// its author instead and sends no hints.
  @Test func aWindowSendsTheHintsOfItsCardsNotes() throws {
    let missing = Fix.event(bob, 10, content: "missing")
    let stored = Fix.event(bob, 20, content: "stored")
    let first = Fix.event(alice, 300, tags: [["q", missing.id.hex, "wss://first.example.com", bob.hex]])
    let second = Fix.event(alice, 200, tags: [["q", missing.id.hex, "wss://second.example.com"]])
    let third = Fix.event(alice, 100, tags: [["q", stored.id.hex, "wss://third.example.com"]])
    let source = HomeTimelineSource(authors: [alice])
    let recorder = SourceBatchRecorder()
    source.start([first, second, third], context: [stored, Fix.profile(alice, 1, name: "Alice")], cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: ids([first, second]), ahead: ids([third]))
    source.growthHold = hold
    let feed = RecordingResolverFeed()
    source.resolverFeed = feed
    recorder.tick(source)
    #expect(
      feed.inputs == [
        .mobileData(false),
        .window(visible: [.note(missing.postName), .note(missing.postName)], ahead: [.profile(bob)]),
      ])
    let hints = try #require(feed.hints.last)
    #expect(Array(hints.keys) == [missing.postName])
    #expect(hints[missing.postName]?.explicit == ["wss://first.example.com", "wss://second.example.com"])
    #expect(hints[missing.postName]?.author == bob)
    #expect(hints[missing.postName]?.referencing == [first.id, second.id])
  }

  /// A job that ended refused (a picture the cache does not hold in mobile data mode) leaves the resolvers' window; a
  /// change of the mode sends the window again, so the rows on screen load without waiting for a scroll.
  @Test func aChangeOfMobileDataModeSendsTheWindowAgain() {
    let post = Fix.event(alice, 100)
    let (source, recorder) = makeSource([post])
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: ids([post]), ahead: [])
    source.growthHold = hold
    source.setMobileData(true)
    let feed = RecordingResolverFeed()
    source.resolverFeed = feed
    recorder.tick(source)
    recorder.tick(source)
    let window = ResolveScheduler.Input.window(visible: [.profile(alice)], ahead: [])
    #expect(feed.inputs == [.mobileData(true), window])
    source.setMobileData(true)
    recorder.tick(source)
    #expect(feed.inputs == [.mobileData(true), window, .mobileData(true)], "the mode did not change")
    source.setMobileData(false)
    recorder.tick(source)
    #expect(feed.inputs == [.mobileData(true), window, .mobileData(true), .mobileData(false), window])
  }

  /// Low Data Mode comes on while the phone is on mobile data: the pictures that loaded through the preview server wait
  /// from then on, and the window goes again with that.
  @Test func picturesThatBeginToWaitSendTheWindowAgain() {
    let post = Fix.event(alice, 100)
    let (source, recorder) = makeSource([post])
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: ids([post]), ahead: [])
    source.growthHold = hold
    source.setMobileData(true, picturesWait: false)
    let feed = RecordingResolverFeed()
    source.resolverFeed = feed
    recorder.tick(source)
    source.setMobileData(true, picturesWait: true)
    recorder.tick(source)
    let window = ResolveScheduler.Input.window(visible: [.profile(alice)], ahead: [])
    let loads = ResolveScheduler.Input.network(ResolveNetwork(mobileData: true, picturesWait: false))
    #expect(feed.inputs == [loads, window, .mobileData(true), window])
  }
}

/// Records what the source tells the resolvers.
@MainActor
private final class RecordingResolverFeed: HomeResolverFeed {
  var inputs: [ResolveScheduler.Input] = []
  /// The hints sent with each window.
  var hints: [[PostName: NoteHints]] = []

  func send(_ input: ResolveScheduler.Input) { inputs.append(input) }

  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
    inputs.append(input)
    hints.append(noteHints)
  }
}

@MainActor
final class SourceBatchRecorder {
  var batches: [TimelineApplyBatch] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}

/// Opens once; waiters before that wait.
@MainActor
final class AsyncGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters.removeAll()
  }
}
