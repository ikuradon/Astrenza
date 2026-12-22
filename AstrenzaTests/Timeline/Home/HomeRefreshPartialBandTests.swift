import NostrKit
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A refresh control that ends with its band partly shown (decision 0002 "Hold"): the user scrolled the list partway
/// into the band while the control spun, and the refresh brought nothing. Its end removes the band's inset, the part
/// still shown lies above the content's top, and UIKit takes the list over it back to that top
/// (`ContainerSimulation.closeRefreshBand`), setting each frame's offset from where it started. Posts that arrive
/// meanwhile wait until that return ended, then land above the post being read, compensated, and the pill counts them.
/// A band scrolled wholly out of view has no return, and the list rests at its top where the user put it: it follows.
@MainActor
@Suite(.serialized)
struct HomeRefreshPartialBandTests {
  typealias Fix = HomeFixtures

  /// Two long posts newer than every shown one, from the live stream.
  static var fresh: [Event] { HomeRefreshTests.newPosts(long: true) }

  /// Part of the band still shown when the control ends, up to the whole band (60 pt, UIKit's control), each with two
  /// long posts arriving in the sixth frame after the end. Every part arms the closing hold; the whole band is the
  /// control that ends at the top of its band. The `partialBandNotHeld` mutant decides from the top with the band: a part
  /// of it arms nothing, the posts apply during the return, and its next frame undoes their compensation.
  @Test(
    arguments: [(12, nil), (30, nil), (48, nil), (60, nil), (30, .partialBandNotHeld)]
      as [(CGFloat, CollectionTimelineMutant?)])
  func postsArrivingWhileAPartlyShownBandClosesLandAboveThePostBeingRead(
    shown: CGFloat, mutant: CollectionTimelineMutant?
  ) async throws {
    let pulled = try await HomeRefreshTests.pull(mutant: mutant)
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    let exposed = try await Self.endShowing(shown, of: pulled)
    let closing = sim.controller.momentum.isClosing
    let rows = Self.fresh.map { HomeTimelineSource.rowID($0.id) }
    var landedDuringReturn = false
    sim.begin("band part closes", moving: true)
    sim.closeRefreshBand { frame in
      if frame == 6 { pulled.source.receive(Self.fresh) }
      if frame > 1, rows.contains(where: { pulled.source.index(of: $0) != nil }) { landedDuringReturn = true }
    }
    sim.idle(5)
    #expect(rows.allSatisfy { pulled.source.index(of: $0) != nil }, "the posts did not land: \(sim.state())")
    let offset = try #require(sim.offset(of: pulled.top))
    let rested = abs(offset) <= ContainerSimulation.threshold
    if mutant == nil {
      #expect(closing, "nothing holds with \(exposed) pt of band shown")
      #expect(!landedDuringReturn, "the posts landed while the band closed")
      #expect(rested, "the post being read moved: \(sim.state())")
      #expect(rows.allSatisfy { (sim.offset(of: $0) ?? 0) < 0 }, "a new post below the ruler")
      #expect(pulled.source.readingAnchor?.rowID == pulled.top)
      #expect(pulled.source.unreadCount == 2, "the pill counts \(pulled.source.unreadCount)")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(!closing, "the mutant armed the closing hold")
      #expect(landedDuringReturn, "the mutant held the posts")
      #expect(!rested, "the mutant kept the post being read: \(sim.state())")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      #expect(sim.violations.contains { $0.kind == .changedWhileBandCloses })
    }
  }

  /// The band scrolled wholly out of view arms nothing: a post that arrives after the refresh ended scrolls in.
  @Test func aBandScrolledOutOfViewLeavesTheListFollowing() async throws {
    let pulled = try await HomeRefreshTests.pull()
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    let exposed = try await Self.endShowing(0, of: pulled)
    #expect(exposed <= 0 && !sim.controller.momentum.isClosing, "\(exposed) pt of band shown")
    sim.beginSetup("band out of view")
    sim.idle(5)
    pulled.source.receive(Self.fresh)
    sim.idle(3)
    let newest = try #require(sim.offset(of: HomeTimelineSource.rowID(Self.fresh[0].id)))
    #expect(abs(newest) <= ContainerSimulation.threshold && pulled.source.unreadCount == 0, "\(sim.state())")
  }

  /// A band part that UIKit does not take back (no return runs, so no end is reported): the closing hold still ends
  /// once the list has rested for the latch's bound (`MomentumLatch.closingSettlePolls` frames), and what waited then
  /// lands, compensated, with the post being read where the end left it; nothing stays held, so a later top post lands
  /// at once.
  @Test func aPartlyShownBandThatDoesNotReturnReleasesTheHoldOnceTheListRested() async throws {
    let pulled = try await HomeRefreshTests.pull()
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    let exposed = try await Self.endShowing(30, of: pulled)
    try #require(exposed > 0 && sim.controller.momentum.isClosing, "no closing hold armed: \(sim.state())")
    let restingAt = try #require(sim.offset(of: pulled.top))
    let rows = Self.fresh.map { HomeTimelineSource.rowID($0.id) }
    sim.begin("band part stays", moving: false)
    pulled.source.receive(Self.fresh)
    var frames = 0
    while pulled.source.index(of: rows[0]) == nil && frames < 3 * MomentumLatch.closingSettlePolls {
      frames += 1
      sim.step()
    }
    #expect(frames >= MomentumLatch.closingSettlePolls - 1, "released after \(frames) frames at rest")
    #expect(frames <= MomentumLatch.closingSettlePolls + 1, "released after \(frames) frames at rest")
    #expect(!sim.controller.momentum.isHolding, "the hold is still on")
    let offset = try #require(sim.offset(of: pulled.top))
    #expect(abs(offset - restingAt) <= ContainerSimulation.threshold, "the post being read moved: \(sim.state())")
    #expect(pulled.source.unreadCount == 2, "the pill counts \(pulled.source.unreadCount)")
    let later = Fix.event(HomeRefreshTests.author, 3_300, content: "later " + HomeRefreshTests.longText)
    pulled.source.receive([later])
    sim.idle(2)
    #expect(pulled.source.index(of: HomeTimelineSource.rowID(later.id)) != nil, "a later top post was held")
    #expect(pulled.source.unreadCount == 3, "the pill counts \(pulled.source.unreadCount)")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  // MARK: Steps

  /// With the control spinning, the user drags the list up by the band less `shown` and lifts the finger at rest; the
  /// refresh then ends with nothing, which ends the control. Returns how much of the band the list still shows above
  /// the content's top, which must be `shown` (the whole band at most).
  static func endShowing(_ shown: CGFloat, of pulled: HomeRefreshTests.Pulled) async throws -> CGFloat {
    let sim = pulled.sim
    let collectionView = sim.collectionView
    try #require(shown <= pulled.band + ContainerSimulation.threshold, "more than the band: \(pulled.band)")
    let target = min(shown, pulled.band)
    sim.beginSetup("drag into the band")
    sim.momentum.isTracking = true
    var left = pulled.band - target
    while left > 0 {
      let distance = min(10, left)
      sim.step(scroll: distance)
      left -= distance
    }
    sim.momentum.isTracking = false
    sim.idle(5)
    try #require(pulled.control.isRefreshing, "the control ended before the refresh")
    sim.begin("refresh ends", moving: false)
    try await HomeRefreshTests.endFetch(pulled)
    sim.step()
    try #require(!pulled.control.isRefreshing, "the control kept spinning")
    let exposed = -collectionView.adjustedContentInset.top - collectionView.contentOffset.y
    try #require(abs(exposed - target) <= ContainerSimulation.threshold, "\(exposed) pt shown: \(sim.state())")
    return max(0, exposed)
  }
}
