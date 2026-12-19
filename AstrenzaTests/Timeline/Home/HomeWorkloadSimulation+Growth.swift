import HomeTimeline
import NostrKit
import ResolverCore

@testable import Astrenza
@testable import TimelineSources

/// The home workload's growths: which jobs a fling's coast receives, and the check of each momentum's release.
extension HomeWorkloadSimulation {
  /// Whether post `id`'s held growth is its media box's: the media frame its row shows is of another height than its
  /// post's now (a change of the box's width alone grows nothing).
  func changesMedia(_ id: EventID) -> Bool {
    let row = HomeTimelineSource.rowID(id)
    guard case .post(let shown)? = source.row(row)?.content, let post = source.post(row),
      let old = WorkloadMediaKeys.shown(shown), let new = WorkloadMediaKeys.shown(post)
    else { return false }
    return old.key != new.key && old.height != new.height
  }

  /// The jobs the resolvers park for a fling's coast (`WorkloadResolvers.parksGrowth`): a link page until a link card's
  /// growth was held (unless pages name nothing), and a single picture without `imeta dim` on a shown row, whose
  /// picture changes its box's height, until a media box's was.
  func parks(_ job: ResolveJob) -> Bool {
    switch job {
    case .preview:
      return !resolvers.pagesNameNothing && tally.growthsHeld == tally.mediaGrowthsHeld
    case .image(let url, .media):
      guard tally.mediaGrowthsHeld == 0 else { return false }
      let size = WorkloadResolvers.picture(for: url)
      let aspect = PictureSize(scaling: size.sourceWidth, size.sourceHeight).map(HomeMediaLayout.picture)
      guard let aspect, aspect > HomeMediaLayout.capAspect else { return false }
      return source.rowIDs.contains { id in
        guard let post = source.post(id) else { return false }
        return post.learningMediaURL == url && post.resolved.mediaSize == nil
      }
    default:
      return false
    }
  }

  /// Every top insert and every growth held during the momentum applied in the frame that ended it, in one batch, with
  /// one release: the inserts inserted, the growths declared.
  func checkRelease(
    held: [EventID], growth: [EventID], media: [EventID], releasesBefore: Int, reason: GrowthHoldRelease
  ) {
    let log = source.changes.holdLog
    let releases = Array(log.releases.dropFirst(releasesBefore))
    guard !held.isEmpty || !growth.isEmpty else { return }
    tally.heldTop += held.count
    tally.growthsHeld += growth.count
    tally.mediaGrowthsHeld += media.count
    let expected = Set(held.filter { source.post(HomeTimelineSource.rowID($0)) != nil }.map(HomeTimelineSource.rowID))
    let inserted = Set(sim.frameBatches.flatMap(\.insertedIDs))
    let grown = Set(growth.map(HomeTimelineSource.rowID).filter { source.index(of: $0) != nil })
    let declared = Set(sim.frameBatches.flatMap(\.heightChanges.keys))
    let problems = [
      releases.count == 1 ? nil : "\(releases.count) releases",
      releases.first?.reason == reason ? nil : "reason \(releases.first?.reason.rawValue ?? "none")",
      log.releasedWhileDecelerating == 0 ? nil : "\(log.releasedWhileDecelerating) released while decelerating",
      source.changes.heldCount == 0 ? nil : "\(source.changes.heldCount) still held",
      sim.frameBatches.count == 1 ? nil : "\(sim.frameBatches.count) batches in the release frame",
      expected.isSubset(of: inserted) ? nil : "\(expected.subtracting(inserted).count) held posts not inserted",
      grown.isSubset(of: declared) ? nil : "\(grown.subtracting(declared).count) held growths not declared",
    ].compactMap { $0 }
    if !problems.isEmpty { sim.record(.releaseNotOneBatch, problems.joined(separator: "; ")) }
  }
}
