import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// Where the exception's conditions do not hold, so the usual rule keeps the post at the top of the screen.
extension LoadRowExceptionTests {
  /// A lower-half tap loads the newer end and creates no token: its posts land above the row and the post at the top
  /// stays within 1 pt. The `exceptionOnNewerEnd` mutant creates a token for it and keeps the row's lower neighbour.
  @Test(arguments: [nil, CollectionTimelineMutant.exceptionOnNewerEnd])
  func aNewerEndTakesNoException(mutant: CollectionTimelineMutant?) throws {
    let list = List(mutant: mutant)
    defer { list.sim.tearDown() }
    try #require(try list.place(.lowerHalf) == .newer, "the row below the middle is not in the lower half")
    let anchor = try #require(list.anchor)
    let before = try #require(list.sim.offset(of: anchor))
    list.tap()
    #expect((list.sim.controller.tapToken != nil) == (mutant != nil))
    list.deliver(Array(Gap.newerPosts[..<6]))
    list.sim.idle(2)
    let moved = try #require(list.sim.offset(of: anchor)) - before
    if mutant != nil {
      #expect(moved < -ContainerSimulation.threshold, "the mutant kept the post at the top")
      return
    }
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(moved) pt")
    #expect(list.sim.exceptionHolds == 0)
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// An older end that ends during a momentum waits for its end, and the momentum ended the token: the held fill applies
  /// under the usual rule and the post at the top stays within 1 pt. The `exceptionOnHeldFill` mutant keeps the token
  /// through the momentum and takes the exception for the fill it held.
  @Test(arguments: [nil, CollectionTimelineMutant.exceptionOnHeldFill])
  func aFillHeldByAMomentumTakesNoException(mutant: CollectionTimelineMutant?) throws {
    let list = List(mutant: mutant)
    defer { list.sim.tearDown() }
    let heard = Heard(list.source)
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != Gap.gapID, "the gap row is the row the list keeps in place")
    let before = try #require(list.sim.offset(of: anchor))
    list.tap()
    list.deliver(Gap.olderPosts)
    list.sim.begin("coast", moving: true)
    list.sim.momentum.isDecelerating = true
    list.sim.step()
    let counted = list.batches.count
    list.end(gaps: [Gap.left])
    list.sim.idle(3)
    #expect(list.batchesInserting(Gap.ids(Gap.olderPosts), since: counted).isEmpty, "the fill applied in the momentum")
    list.sim.momentum.isDecelerating = false
    list.sim.idle(4)

    #expect(list.batchesInserting(Gap.ids(Gap.olderPosts), since: counted).count == 1)
    let moved = try #require(list.sim.offset(of: anchor)) - before
    if mutant != nil {
      #expect(moved < -ContainerSimulation.threshold, "the mutant kept the post at the top")
      return
    }
    #expect(heard.ends == [.deceleration], "the token ended by \(heard.ends)")
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(moved) pt")
    #expect(list.sim.exceptionHolds == 0)
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// The post right above the gap row quotes a note not stored yet. After the tap the note arrives: the quote grows,
  /// declared and compensated against the post at the top, and pushes the gap row's lower neighbour below the screen.
  /// The fill then applies under the usual rule, since the neighbour does not show, and the post at the top stays within
  /// 1 pt. The `exceptionNeighbourOffScreen` mutant keeps the neighbour it cannot show.
  @Test(arguments: [nil, CollectionTimelineMutant.exceptionNeighbourOffScreen])
  func aLowerNeighbourBelowTheScreenTakesNoException(mutant: CollectionTimelineMutant?) throws {
    let quoted = HomeFixtures.event(HomeFixtures.key(3), 40, content: EndSpaceTests.tallText)
    let quote = HomeFixtures.event(Gap.alice, 96_100, tags: [["q", quoted.id.hex]], content: "quoting a note")
    let list = List(mutant: mutant) { page in Array(page.dropLast()) + [quote] }
    defer { list.sim.tearDown() }
    // A short screen: the quote's growth reaches past its bottom.
    list.sim.beginSetup("short screen")
    list.sim.step(before: { EndSpaceTests.moveView(of: list.sim, down: 500) })
    list.sim.idle(2)
    let gap = Gap.gapID
    // Right above the middle, not a quarter down: there the quoting post would lie mostly above the short screen's top,
    // and the gap row would be the row the list keeps in place.
    let tap = try list.place(gap) { (tap: TimelineLoadTap) -> Double in
      tap.rowMinY + tap.rowHeight - (tap.viewportMinY + tap.viewportMaxY) / 2
    }
    try #require(tap.end == .older, "the row above the middle is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != gap, "the gap row is the row the list keeps in place")
    list.tap()
    list.sim.step { list.source.receive([quoted]) }
    list.sim.idle(2)
    let neighbour = try #require(list.below(gap))
    let shown = list.sim.visibleRows().map(\.rowID)
    try #require(!shown.contains(neighbour), "the lower neighbour still shows: \(list.sim.state())")
    try #require(list.sim.controller.tapToken != nil, "the quote's growth ended the token")
    let before = try #require(list.sim.offset(of: anchor))

    list.sim.begin("fill", moving: false)
    list.deliver(Gap.olderPosts)
    list.end(gaps: [Gap.left])
    list.sim.idle(4)

    #expect(list.index(gap) == nil, "the fill did not apply")
    let moved = try #require(list.sim.offset(of: anchor)) - before
    if mutant != nil {
      #expect(moved < -ContainerSimulation.threshold, "the mutant kept the post at the top")
      return
    }
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(moved) pt")
    #expect(list.sim.exceptionHolds == 0)
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// A profile list's gap row tapped in the upper half loads its newer end and creates no token: its posts land above
  /// the row and the post at the top stays within 1 pt. The `profileFillTakesException` mutant accepts the older end,
  /// and its fill takes the exception.
  @Test(arguments: [nil, HomeTimelineMutant.profileFillTakesException])
  func aProfileListTakesNoException(homeMutant: HomeTimelineMutant?) throws {
    let list = List(profile: true, homeMutant: homeMutant)
    defer { list.sim.tearDown() }
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != Gap.gapID, "the gap row is the row the list keeps in place")
    let before = try #require(list.sim.offset(of: anchor))
    list.tap()
    #expect((list.sim.controller.tapToken != nil) == (homeMutant != nil))
    let posts = (0..<6).map { Gap.post(Gap.alice, 53_000 - 250 * Int64($0)) }
    list.deliver(posts)
    list.end(gaps: [Gap.left])
    list.sim.idle(4)

    let moved = try #require(list.sim.offset(of: anchor)) - before
    if homeMutant != nil {
      #expect(list.sim.exceptionHolds == 1 && moved < -ContainerSimulation.threshold, "the mutant took no exception")
      return
    }
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(moved) pt")
    #expect(list.sim.exceptionHolds == 0)
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }
}
