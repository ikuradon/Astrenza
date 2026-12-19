import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A repost's growth held through a momentum (decision 0002, "Content-sized rows", "Reposts"): nothing later its post
/// gets reaches its row before the release, even a deletion of its target that brings its layout back to the
/// placeholder the row shows, and the batch that ends the momentum applies the post as it then is, once, measured.
extension EndSpaceTests {
  /// When the target of a held repost is deleted.
  enum HeldTargetDeletion: String, CaseIterable, Sendable {
    /// In a later frame of the momentum that holds the target's arrival.
    case inTheCoast
    /// In the frame that ends the momentum.
    case onRelease
    /// In the coast, with the `heldGrowthShowsLaterResolve` mutant, which lets the deletion through.
    case inTheCoastLetThrough

    var mutant: HomeTimelineMutant? { self == .inTheCoastLetThrough ? .heldGrowthShowsLaterResolve : nil }
  }

  /// A visible repost (a closed home window, a profile list) shows its loading placeholder; its tall target arrives
  /// while the list decelerates and is held; its author deletes it before the release. The row draws the loading
  /// placeholder until the momentum ends, no batch of the coast updates it, and the one batch that ends the momentum
  /// draws "Deleted note" and measures the row, whose height is the placeholder's again.
  @Test(arguments: ClosingList.allCases, HeldTargetDeletion.allCases)
  func aHeldTargetDeletedBeforeTheReleaseKeepsTheRowUntilTheReleaseMeasuresIt(
    shape: ClosingList, deletion: HeldTargetDeletion
  ) throws {
    let (target, repost) = reposted(Self.tallText, at: 2_995)
    let row = HomeTimelineSource.rowID(repost.id)
    let source = repostSource(shape, events: middle + [repost], context: [], mutant: deletion.mutant)
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(2)
    #expect(sim.visibleRows().contains { $0.rowID == row }, "the repost is not on screen: \(sim.state())")
    let loading = try #require(Self.shownPost(row, in: source))
    #expect(loading.card?.state == .loading)
    let height = try #require(Self.height(row, in: sim))
    sim.begin("target held", moving: true)
    sim.momentum.isDecelerating = true
    let coast = batches.count
    sim.step { source.receive([target]) }
    sim.idle(2)
    #expect(source.changes.heldCount == 1)
    #expect(Self.shownPost(row, in: source) == loading)
    let deleted = Fix.deletion(carol, 3_100, of: [target.id])
    if deletion != .onRelease {
      sim.step { source.receive([deleted]) }
      sim.idle(2)
    }
    let coasted = batches.dropFirst(coast)
    if deletion.mutant != nil {
      #expect(coasted.contains { $0.updatedIDs.contains(row) }, "the mutant did not let the deletion through")
      #expect(Self.shownPost(row, in: source)?.card?.note?.isDeleted == true)
      return
    }
    #expect(!coasted.contains { $0.updatedIDs.contains(row) || $0.heightChanges.keys.contains(row) })
    #expect(Self.shownPost(row, in: source) == loading, "the held row changed during the momentum")
    #expect(source.changes.heldCount == 1)
    sim.momentum.isDecelerating = false
    let released = batches.count
    sim.step { if deletion == .onRelease { source.receive([deleted]) } }
    sim.idle(3)
    let release = batches.dropFirst(released).filter { $0.updatedIDs.contains(row) }
    #expect(release.count == 1, "applied in \(release.count) batches")
    #expect(release.first?.heightChanges[row] == .some(nil), "the release did not measure the row")
    #expect(source.changes.heldCount == 0)
    let final = try #require(Self.shownPost(row, in: source))
    #expect(final.card?.note?.isDeleted == true)
    #expect(HomeTimelineSource.layout(of: final) == HomeTimelineSource.layout(of: loading))
    #expect(Self.height(row, in: sim) == height)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The post row `row` shows.
  static func shownPost(_ row: TimelineRowID, in source: HomeTimelineSource) -> HomePost? {
    guard case .post(let post)? = source.row(row)?.content else { return nil }
    return post
  }
}
