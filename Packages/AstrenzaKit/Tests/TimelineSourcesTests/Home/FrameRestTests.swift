import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The frames of a list go slow while nothing happens and come back at once when something does (`FrameRest`). Here a
/// frame is a tick the test makes; the driver only notes whether it may rest.
@MainActor @Suite(.hangCap)
struct FrameRestTests {
  let alice = HomeFixtures.key(1)

  @MainActor final class List: TimelineGrowthHold {
    var isAtRest = true
    var structure = false
    var state = GrowthHoldScrollState.atRest
    var released: GrowthHoldRelease?
    func pollMomentum() -> GrowthHoldRelease? { released }
    func holds(_ id: TimelineRowID) -> Bool { structure }
    func holdsStructure() -> Bool { structure }
    var releasesPerFrame: Bool { false }
    var scrollState: GrowthHoldScrollState { state }
  }

  @MainActor final class Home {
    let frames = ManualFrameDriver()
    let list = List()
    let source: HomeTimelineSource
    private(set) var now = 0.0

    init(_ alice: PublicKey, posts: Int = 3) {
      source = HomeTimelineSource(
        authors: [alice], diagnosticsName: "home", rowCap: HomeMaterializer.defaultRowCap, mutant: nil,
        host: .manual(frames))
      source.growthHold = list
      source.start((1...posts).reversed().map { HomeFixtures.event(alice, 100 + Int64($0)) }, cut: false)
      source.start()
    }

    func tick(_ count: Int = 1) {
      for _ in 0..<count {
        now += 1.0 / 60
        frames.fire(at: now)
      }
    }

    /// Until the frames rest, some ticks more than it takes.
    func rest() {
      tick(FrameRest.quietTicks * 3)
      #expect(frames.isResting)
    }
  }

  /// A post that arrives, a scroll, the pill, a restore, a pull and the gaps the sync reports each wake the frames before
  /// the next tick, and the frames rest again after it.
  @Test func framesRestWhileNothingHappensAndWakeAtOnce() {
    let home = Home(alice)
    let wakes: [(String, () -> Void)] = [
      ("a post", { home.source.receive([HomeFixtures.event(alice, 500)]) }),
      ("the list was touched, scrolls or was laid out", { home.source.wakeFrames() }),
      ("the pill", { home.source.jumpToNewest() }),
      (
        "a restore",
        { home.source.requestRestore(TimelineAnchor(rowID: home.source.rowIDs[0], offset: 0), holdsPosition: false) }
      ),
      ("a pull", { home.source.refresh() }),
      ("a gap", { home.source.showGaps([101...102]) }),
      ("the list came back to the screen", { home.source.start() }),
    ]
    for (name, wake) in wakes {
      home.rest()
      wake()
      #expect(!home.frames.isResting, "\(name)")
      home.source.didRestore()
    }
    home.rest()
    #expect(home.source.rowIDs.contains(HomeTimelineSource.rowID(HomeFixtures.event(alice, 500).id)))
  }

  /// What a momentum holds applies in the first tick after it: the frames never rest while the list moves or waits for
  /// the end of a move, also when no tick finds anything to do.
  @Test func framesDoNotRestWhileTheListMoves() {
    let home = Home(alice)
    home.rest()
    home.source.wakeFrames()
    (home.list.isAtRest, home.list.structure) = (false, true)
    home.list.state = GrowthHoldScrollState(decelerating: true)
    home.source.receive([HomeFixtures.event(alice, 500)])
    home.tick(FrameRest.quietTicks * 3)
    #expect(!home.frames.isResting)
    #expect(home.source.rowIDs.count == 3)
    (home.list.isAtRest, home.list.structure, home.list.state, home.list.released) = (true, false, .atRest, .stopped)
    home.tick()
    #expect(home.source.rowIDs.count == 4)
  }

  /// The unread posts are counted again only when something changed, and then in the next tick.
  @Test func unreadPostsAreCountedWhenSomethingChanged() {
    let home = Home(alice)
    home.source.restore(
      HomeRestore(
        saved: HomeSavedPosition(
          post: HomeFixtures.event(alice, 101).id, offset: 0,
          marker: HomeOrder(createdAt: 101, id: HomeFixtures.event(alice, 101).id)), order: nil))
    home.source.didRestore()
    home.rest()
    #expect(home.source.unreadCount == 2)
    #expect(!home.source.countIsStale)
    home.source.receive([HomeFixtures.event(alice, 500)])
    #expect(home.source.countIsStale)
    home.tick()
    #expect(home.source.unreadCount == 3)
    home.rest()
    #expect(!home.source.countIsStale)
  }
}
