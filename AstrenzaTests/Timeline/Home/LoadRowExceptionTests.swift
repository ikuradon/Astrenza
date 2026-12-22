import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The upper-half exception in the frame-stepped container (decision 0002, "Gap load, Anchoring"): an upper-half tap on
/// a load row whose source accepts its older end creates the list's tap token, and the batch that applies the tap's
/// fill alone keeps the row's lower neighbour in place instead of the post at the top of the screen, while nothing
/// ended the token and that neighbour shows. Every end of the token (`TapTokenEnd`) leaves the fill to the usual rule,
/// and the source hears it. The cases measure the rows directly; the frame-by-frame judge follows the token the list
/// holds.
@MainActor
@Suite(.serialized)
struct LoadRowExceptionTests {
  typealias List = GapEndTests.GapList
  typealias Gap = GapEndTests

  /// A gap far below the screen, between two older posts: the other load row an `otherTap` taps, from the lower half.
  static let farGap: ClosedRange<Int64> = 47_001...47_050
  static var farGapID: TimelineRowID { HomeGap.rowID(lowerBound: farGap.lowerBound) }

  /// One fill batch of a tap token the source heard.
  struct HeardFill {
    let token: Int
    let kept: TimelineRowID?
    /// Why the fill applied under the usual rule (`nil`: by the exception).
    let usual: TapTokenUsual?

    var exception: Bool { usual == nil }
  }

  /// What the source heard of the list's tap tokens.
  @MainActor
  final class Heard {
    private(set) var ends: [TapTokenEnd] = []
    private(set) var fills: [HeardFill] = []

    init(_ source: HomeTimelineSource) {
      source.tapTokenEndHeard = { [weak self] _, reason, _ in self?.ends.append(reason) }
      source.tapTokenFillHeard = { [weak self] token, kept, usual, _ in
        self?.fills.append(HeardFill(token: token, kept: kept, usual: usual))
      }
    }
  }

  /// How a gap row's fill applied after an upper-half tap.
  struct Outcome {
    /// How far the post the list kept in place before the fill moved (negative: up).
    let anchorMoved: CGFloat
    /// How far the gap row's lower neighbour moved.
    let neighbourMoved: CGFloat
    /// The ends of the token the source heard.
    let heard: [TapTokenEnd]
    /// Batches the frame judge saw keep the lower neighbour by the exception.
    let exceptionHolds: Int
    /// The list applied the fill once, by the exception, and kept the gap row's lower neighbour, as the source heard it.
    let tookException: Bool
    let violations: [SimulationViolation]
  }

  /// The gap row a quarter down the screen under the post the list keeps in place, tapped through the list (an
  /// older end), the first part of its slice delivered, then `reason`'s event, then the rest and the load's end; the
  /// post kept in place before the fill and the row's lower neighbour measured around it. `surviving`: the end
  /// `endTapToken(_:)` drops (the `tokenSurvives` mutants).
  func run(
    _ reason: TapTokenEnd, surviving: TapTokenEnd? = nil, mutant: CollectionTimelineMutant? = nil
  ) throws -> Outcome {
    let extra = reason == .otherTap ? [Self.farGap] : []
    let list = List(mutant: mutant, extraGaps: extra)
    defer { list.sim.tearDown() }
    list.sim.controller.survivingTapTokenEnd = surviving
    let heard = Heard(list.source)
    let gap = Gap.gapID
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    list.tap()
    try #require(list.sim.controller.tapToken?.rowID == gap, "the upper-half tap created no token")
    list.deliver(Array(Gap.olderPosts[..<6]))
    list.sim.beginSetup(reason.rawValue)
    try act(reason, on: list)
    let anchor = try #require(list.anchor)
    try #require(anchor != gap, "the gap row is the row the list keeps in place after \(reason)")
    let neighbour = try #require(list.below(gap))
    let anchorBefore = try #require(list.sim.offset(of: anchor))
    let neighbourBefore = try #require(list.sim.offset(of: neighbour))

    list.sim.begin("fill", moving: false)
    list.deliver(Array(Gap.olderPosts[6...]))
    list.end(gaps: [Gap.left] + extra)
    list.sim.idle(4)

    try #require(list.index(gap) == nil, "the fill did not apply")
    return Outcome(
      anchorMoved: try #require(list.sim.offset(of: anchor)) - anchorBefore,
      neighbourMoved: try #require(list.sim.offset(of: neighbour)) - neighbourBefore, heard: heard.ends,
      exceptionHolds: list.sim.exceptionHolds,
      tookException: heard.fills.count == 1 && heard.fills.allSatisfy { $0.exception && $0.kept == neighbour },
      violations: list.sim.violations)
  }

  /// `reason`'s event, as the list meets it.
  private func act(_ reason: TapTokenEnd, on list: List) throws {
    switch reason {
    case .touch, .tracking, .deceleration, .scrollToTop, .showWaiting, .leftScreen, .otherTap:
      actAsTheUser(reason, on: list)
    case .scrollRequest, .restore, .jump, .foreignOffset, .rebuild, .layoutReset:
      try actAsTheApp(reason, on: list)
    }
  }

  private func actAsTheUser(_ reason: TapTokenEnd, on list: List) {
    let sim = list.sim
    let controller = sim.controller
    switch reason {
    case .touch:
      list.touch()
    case .tracking:
      // A drag shorter than a tick: the list tracks it while it scrolls, and the next poll reads no finger.
      sim.step(
        scroll: 8,
        before: {
          sim.momentum.isTracking = true
          controller.scrollViewWillBeginDragging(sim.collectionView)
        },
        afterScroll: { sim.momentum.isTracking = false })
      sim.idle(2)
    case .deceleration:
      sim.momentum.isDecelerating = true
      sim.step()
      sim.momentum.isDecelerating = false
      sim.idle(2)
    case .scrollToTop:
      _ = controller.scrollViewShouldScrollToTop(sim.collectionView)
      sim.idle(2)
    case .showWaiting:
      sim.step(userAction: true) { controller.pendingPillTapped() }
      sim.idle(2)
    case .leftScreen:
      controller.viewWillDisappear(false)
      sim.idle(2)
    default:
      // Another load row, far below the screen: a lower-half tap, which loads its newer end and creates no token.
      sim.step { controller.loadRowTapped(Self.farGapID) }
      sim.idle(2)
    }
  }

  private func actAsTheApp(_ reason: TapTokenEnd, on list: List) throws {
    let sim = list.sim
    let controller = sim.controller
    switch reason {
    case .scrollRequest:
      // A scripted scroll of no distance: the request alone, in a batch of the rows the list shows.
      let batch = TimelineApplyBatch(
        time: list.source.currentTime, rowIDs: controller.ids, insertedIDs: [], removedIDs: [], updatedIDs: [],
        heightChanges: [:], scrollRequests: [TimelineScrollRequest(id: 1, delta: 0)])
      controller.apply(batch)
      sim.idle(2)
    case .restore, .jump:
      // The post kept in place, restored where it is; for a jump, one that is not the unread badge's, whose tap ends the
      // token before the jump places its row (`anOverlayTapEndsTheTokenAtTheTap`).
      let reference = try #require(controller.compensationReference())
      list.source.requestRestore(
        TimelineAnchor(rowID: reference.id, offset: reference.offset), holdsPosition: reason == .restore)
      controller.applyPendingRestore()
      sim.idle(2)
    case .foreignOffset:
      sim.step(before: { EndSpaceTests.moveView(of: sim, down: 0.5) })
      sim.idle(2)
    case .rebuild:
      controller.listDismantled()
      sim.idle(2)
    default:
      controller.update(dynamicTypeSize: .xLarge, activation: .none)
      sim.idle(2)
    }
  }

  /// Each end of the token leaves the fill to the usual rule: the post at the top of the screen stays within 1 pt and
  /// the posts push the gap row's lower neighbour down; the source hears the end with its reason.
  @Test(arguments: TapTokenEnd.allCases)
  func eachEndOfTheTokenLeavesTheFillToTheUsualRule(reason: TapTokenEnd) throws {
    let outcome = try run(reason)
    #expect(abs(outcome.anchorMoved) <= ContainerSimulation.threshold, "the post kept moved \(outcome.anchorMoved) pt")
    #expect(outcome.neighbourMoved > ContainerSimulation.threshold, "the lower neighbour stayed")
    #expect(outcome.heard == [reason], "the source heard \(outcome.heard)")
    #expect(outcome.exceptionHolds == 0 && !outcome.tookException)
    #expect(outcome.violations.isEmpty, "\(outcome.violations.prefix(3))")
  }

  /// Every `tokenSurvives` mutant (the list drops that one end) fails its own case: the fill takes the exception, and
  /// the post at the top moves up by the posts. Not judged by that move after a restore: the list still holds the
  /// restored post, the one at the top here, and its next change puts it back. The app never has both, since a load
  /// row's tap ends that hold before it creates the token.
  @Test func everyEndsMutantFailsItsOwnCase() throws {
    for reason in TapTokenEnd.allCases {
      let outcome = try run(reason, surviving: reason)
      #expect(outcome.tookException, "the list that keeps its token after \(reason) took no exception")
      guard reason != .restore else { continue }
      #expect(outcome.anchorMoved < -ContainerSimulation.threshold, "\(reason): the post kept did not move up")
    }
  }

  /// The mutants that keep the token after a touch, a scroll or an inset change take the exception after them.
  @Test(
    arguments: zip(
      [TapTokenEnd.touch, .tracking, .foreignOffset],
      [CollectionTimelineMutant.exceptionAfterTouch, .exceptionAfterScroll, .exceptionAfterInsetChange]))
  func theMutantsThatKeepTheTokenTakeTheException(reason: TapTokenEnd, mutant: CollectionTimelineMutant) throws {
    let outcome = try run(reason, mutant: mutant)
    #expect(outcome.exceptionHolds == 1 && outcome.tookException, "the \(mutant) mutant took no exception")
  }
}
