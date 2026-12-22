import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The pill above the list, tapped while a fill waits for its tick, and the end of a token with its fill.
extension LoadRowExceptionTests {
  /// The fill waits for a tick of its own when the user taps the pill, through the list as the overlay does: the token
  /// ends at the tap, so the next tick applies the fill with the jump and the late post that waits, under the usual rule.
  /// A list that drops that end (`surviving`) applies the fill alone in that tick, by the exception, and what the user
  /// asked for a tick later.
  @Test(arguments: [false, true])
  func thePillsTapEndsTheTokenAtTheTap(surviving: Bool) throws {
    let list = List()
    defer { list.sim.tearDown() }
    let controller = list.sim.controller
    controller.survivingTapTokenEnd = surviving ? .jump : nil
    let heard = Heard(list.source)
    let gap = Gap.gapID
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != gap, "the gap row is the row the list keeps in place")
    let neighbour = try #require(list.below(gap))
    list.tap()
    list.deliver(Gap.olderPosts)
    let late = Gap.post(Gap.alice, 49_950)
    let lateRow = HomeTimelineSource.rowID(late.id)
    list.deliver([late])
    try #require(list.source.waitingLateCount == 1 && list.index(lateRow) == nil, "no late post waits on screen")
    list.end(gaps: [Gap.left])
    try #require(list.source.tapTokens.fill != nil, "the fill does not wait for its tick")
    try #require(heard.ends.isEmpty && list.index(gap) != nil)

    list.sim.beginSetup("pill")
    let applied = list.batches.count
    list.sim.step(userAction: true) { controller.unreadPillTapped() }

    try #require(list.batches.count == applied + 1, "the tap's tick applied \(list.batches.count - applied) batches")
    let batch = try #require(list.batches.last)
    #expect(batch.filledGaps.contains(gap), "the fill did not apply in the tap's tick")
    if surviving {
      #expect(heard.ends.isEmpty && heard.fills.count == 1)
      #expect(heard.fills.first?.exception == true && heard.fills.first?.kept == neighbour, "no exception ran")
      return
    }
    #expect(heard.ends == [.jump], "the source heard \(heard.ends)")
    #expect(heard.fills.isEmpty && batch.tapToken == nil, "the fill applied under the ended token")
    #expect(controller.tapToken == nil)
    let newest = try #require(list.source.rowIDs.first)
    let top = try #require(list.sim.offset(of: newest))
    #expect(abs(top) <= ContainerSimulation.threshold, "the newest post is at \(top)")
    #expect(list.index(lateRow) != nil, "the late post did not show")
  }

  /// The batch that applies a token's fill ends the token in the list too: no later event ends it again, and the source
  /// heard the fill.
  @Test func theFillEndsTheListsToken() throws {
    let list = List()
    defer { list.sim.tearDown() }
    let heard = Heard(list.source)
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    list.tap()
    try #require(list.sim.controller.tapToken != nil, "the upper-half tap created no token")
    list.deliver(Gap.olderPosts)
    list.end(gaps: [Gap.left])
    list.sim.idle(4)
    #expect(heard.fills.count == 1 && heard.fills.first?.exception == true, "no exception ran")
    #expect(list.sim.controller.tapToken == nil && list.source.tapTokens.live == nil, "the token outlived its fill")
    list.touch()
    #expect(heard.ends.isEmpty, "the token ended by \(heard.ends) after its fill")
  }

  /// A batch that applies the fill with other changes, as the source names it, spends the token too: the usual rule, and
  /// the source hears why.
  @Test func aFillThatSharesItsBatchEndsTheListsToken() throws {
    let list = List()
    defer { list.sim.tearDown() }
    let heard = Heard(list.source)
    let controller = list.sim.controller
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    list.tap()
    let token = try #require(controller.tapToken, "the upper-half tap created no token")
    list.sim.beginSetup("shared")
    var batch = TimelineApplyBatch(
      time: list.source.currentTime, rowIDs: controller.ids, insertedIDs: [], removedIDs: [], updatedIDs: [],
      heightChanges: [:], scrollRequests: [])
    batch.sharedTapToken = token.id
    controller.apply(batch)
    #expect(controller.tapToken == nil, "the token outlived its fill")
    #expect(heard.fills.map(\.usual) == [.otherChanges] && heard.fills.first?.token == token.id)
    #expect(heard.ends.isEmpty)
  }
}
