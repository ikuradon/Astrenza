import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A tap on the tab that is shown (docs/spec.md, "Tabs"). iOS scrolls the list to its top for it, and the list does the
/// rest.
@MainActor
@Suite(.serialized)
struct HomeTabTapTests {
  /// What iOS does with the list at the tap: a scroll with no finger and no momentum.
  private func tap(_ list: HomeFollowTests.List) async {
    list.sim.controller.tabTapped()
    let way = list.sim.controller.rulerY
    if way > 1 { for _ in 0..<4 { list.sim.step(scroll: -way / 4) } }
    // The way back begins once the tap is over.
    for _ in 0..<5 { await Task.yield() }
    list.sim.idle(3)
  }

  /// To the top, where the list follows, and back to the very place, with what was unread there and what came since.
  @Test func aTapGoesToTheTopAndTheNextOneBack() async throws {
    let list = HomeFollowTests.List()
    defer { list.sim.tearDown() }
    list.drag(700)
    list.arrive()
    list.sim.idle(3)
    let place = try #require(list.source.readingAnchor)
    #expect(list.source.unreadCount == 1)

    await tap(list)
    #expect(list.source.unreadCount == 0)
    #expect(list.follows(list.arrive()), "the top reached by the tap is not followed")
    await tap(list)
    #expect(abs(try #require(list.sim.offset(of: place.rowID)) - place.offset) <= ContainerSimulation.threshold)
    #expect(list.source.unreadCount == 2)
    let back = try #require(list.source.savedPosition)
    #expect(HomeTimelineSource.rowID(back.post) == place.rowID)
  }

  /// Whoever reads on from the top is not taken back to a place from before.
  @Test func aPlaceIsForgottenOnceTheReaderScrollsOn() async throws {
    let list = HomeFollowTests.List()
    defer { list.sim.tearDown() }
    list.drag(700)
    await tap(list)
    list.goToTheTop()
    let top = try #require(list.source.rowIDs.first)
    await tap(list)
    #expect(abs(try #require(list.sim.offset(of: top))) <= ContainerSimulation.threshold)
  }
}
