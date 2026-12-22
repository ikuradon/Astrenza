import Foundation
import HomeTimeline
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

extension HomeWorkloadSimulation {
  struct Tally: CustomStringConvertible {
    var frames = 0
    var top = 0
    var late = 0
    var removed = 0
    var resolved = 0
    var appended = 0
    var heldTop = 0
    var momentums = 0
    var lateWaited = 0
    var pillTaps = 0
    /// Frames in which a late change waited under R11.
    var waitingFrames = 0
    var deletionExercises = 0
    var newestRemovalExercises = 0
    /// Badge taps (jump to newest), and the top posts the momentum held when the badge was tapped.
    var jumps = 0
    var jumpHeld = 0
    /// The relaunch restore: the restored post's distance from its saved offset, and the frames it stayed pinned.
    var restoreError: Double?
    var restorePinnedFrames = 0
    /// The unread count right after the relaunch, and the posts the relaunch's span counted.
    var restoredUnread = 0
    var relaunchSpan = 0
    /// Scan row taps by the end they loaded, and the posts they brought.
    var scanEnds: [String] = []
    /// Scan row fills that kept the row's lower neighbour by the upper-half exception.
    var scanExceptions = 0
    var scanned = 0
    /// Gap loads (UX-3): taps, loads that ended failed (tappable with a reason), gap rows a load closed, and where the
    /// middle gap row was.
    var gapLoads = 0
    /// Posts gap loads brought.
    var filled = 0
    var gapFailures = 0
    var gapRowsClosed = 0
    var gapPositions: [String] = []
    /// The ends the middle gap's taps through the list loaded (the lower half's newer end, the upper half's older end).
    var gapTapEnds: [String] = []
    /// The ends of the middle gap's loads that applied with the gap row as the row the list keeps in place.
    var gapAnchoredEnds: [String] = []
    /// Middle gap fills that kept the row's lower neighbour by the upper-half exception.
    var gapExceptions = 0
    /// The backfill exercise: where the gap row was, the middle gap rows it loaded, and the most late changes waiting
    /// at once, beyond those before the return, while the list decelerated through the backfill.
    var backfillPositions: [String] = []
    var backfillLoaded = 0
    var backfillHeld = 0
    /// Rows whose height change a batch declared (a link card, a media box, a repost's target or a quote's note that
    /// resolved: decision
    /// 0002, "Content-sized rows"), those above the reading position when it applied, and those a momentum held until
    /// its end.
    var growths = 0
    var growthsAboveAnchor = 0
    var growthsHeld = 0
    /// Of those, the media boxes' (a single picture without `imeta dim` that learned its size).
    var mediaGrowths = 0
    var mediaGrowthsAboveAnchor = 0
    var mediaGrowthsHeld = 0
    /// Of those, the reposts' (a target that arrived, changed its layout or went).
    var repostGrowths = 0
    var repostGrowthsAboveAnchor = 0
    var repostGrowthsHeld = 0
    /// Of the reposts' growths, those whose target a note lookup stored.
    var repostsLookedUp = 0
    /// Of those, the quote cards' (a note that arrived, changed its layout or went), and of them those whose note a
    /// note lookup stored.
    var quoteGrowths = 0
    var quoteGrowthsAboveAnchor = 0
    var quoteGrowthsHeld = 0
    var quotesLookedUp = 0
    /// Quote cards a tap revealed: a declared height change of the row, a growth but neither a repost's nor a quote's.
    var quoteReveals = 0
    /// Of those, the link cards' (a page's preview, then its picture's aspect), read from the card itself.
    var linkGrowths = 0
    var linkGrowthsHeld = 0
    /// Shrinks at the end of the list that left less content below the screen's top than the screen shows
    /// (`endShrinkExercise()`).
    var endShrinks = 0

    var description: String {
      "frames \(frames) top \(top) late \(late) removed \(removed) resolved \(resolved) appended \(appended) "
        + "held top \(heldTop) in \(momentums) momentums, late waited \(lateWaited) (\(waitingFrames) frames), pill taps \(pillTaps), "
        + "deletion exercises \(deletionExercises), newest removal exercises \(newestRemovalExercises), "
        + "jumps \(jumps) (held \(jumpHeld)), restore error \(restoreError.map { ContainerSimulation.format($0) } ?? "none") "
        + "pinned \(restorePinnedFrames) frames, unread \(restoredUnread) after it, gap loads \(gapLoads) (posts \(filled), failed \(gapFailures), closed \(gapRowsClosed)) "
        + "at \(gapPositions.joined(separator: "/")) (tapped \(gapTapEnds.joined(separator: "/")), kept \(gapAnchoredEnds.joined(separator: "/")), exceptions \(gapExceptions)), growths \(growths) (above \(growthsAboveAnchor), held \(growthsHeld)) "
        + "media \(mediaGrowths) (above \(mediaGrowthsAboveAnchor), held \(mediaGrowthsHeld)) "
        + "reposts \(repostGrowths) (above \(repostGrowthsAboveAnchor), held \(repostGrowthsHeld), looked up \(repostsLookedUp)), "
        + "quotes \(quoteGrowths) (above \(quoteGrowthsAboveAnchor), held \(quoteGrowthsHeld), looked up \(quotesLookedUp)), reveals \(quoteReveals), "
        + "links \(linkGrowths) (held \(linkGrowthsHeld)), "
        + "end shrinks \(endShrinks), span \(relaunchSpan) scans \(scanEnds.joined(separator: "/")) (posts \(scanned), exceptions \(scanExceptions))"
        + (backfillPositions.isEmpty
          ? ""
          : ", backfill at \(backfillPositions.joined(separator: "/")) (loaded \(backfillLoaded), held \(backfillHeld))")
    }
  }
}

extension HomeWorkloadSimulation.Tally {
  /// Adds the counts that show a seed's rules were exercised (the totals across seeds).
  mutating func addExercises(of seed: Self) {
    gapPositions += seed.gapPositions
    gapTapEnds += seed.gapTapEnds
    gapAnchoredEnds += seed.gapAnchoredEnds
    gapExceptions += seed.gapExceptions
    heldTop += seed.heldTop
    waitingFrames += seed.waitingFrames
    lateWaited += seed.lateWaited
    jumpHeld += seed.jumpHeld
    growths += seed.growths
    growthsAboveAnchor += seed.growthsAboveAnchor
    growthsHeld += seed.growthsHeld
    mediaGrowths += seed.mediaGrowths
    mediaGrowthsAboveAnchor += seed.mediaGrowthsAboveAnchor
    mediaGrowthsHeld += seed.mediaGrowthsHeld
    repostGrowths += seed.repostGrowths
    repostGrowthsAboveAnchor += seed.repostGrowthsAboveAnchor
    repostGrowthsHeld += seed.repostGrowthsHeld
    repostsLookedUp += seed.repostsLookedUp
    linkGrowths += seed.linkGrowths
    linkGrowthsHeld += seed.linkGrowthsHeld
    quoteGrowths += seed.quoteGrowths
    quoteGrowthsAboveAnchor += seed.quoteGrowthsAboveAnchor
    quoteGrowthsHeld += seed.quoteGrowthsHeld
    quotesLookedUp += seed.quotesLookedUp
    quoteReveals += seed.quoteReveals
  }
}

extension HomeWorkloadSimulation {
  /// Counts what `batch` applied into the tally.
  func count(_ batch: TimelineApplyBatch) {
    if !batch.filledGaps.isEmpty {
      gapFillBatches += 1
      lastGapFill = batch
    }
    let late = batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
    tally.late += late
    tally.removed += batch.removedIDs.count
    tally.resolved += batch.updatedIDs.count
    let grown = batch.heightChanges.keys.filter(Self.isPostRow)
    let media = mediaKeys.changed(in: batch) { source.post($0) }.grown
    // A reveal changes the quote's layout, or the repost's that draws it: counted as a reveal, not a growth.
    let revealed = revealing.filter { row in
      guard batch.heightChanges.keys.contains(row), let post = source.post(row) else { return false }
      return !HomeTimelineSource.layout(of: post).quotes.contains(.covered)
    }
    revealing.subtract(revealed)
    tally.quoteReveals += revealed.count
    let reposts = repostKeys.changed(in: batch) { source.post($0) }.subtracting(revealed)
    let quotes = quoteKeys.changed(in: batch) { source.post($0) }.subtracting(revealed)
    tally.growths += grown.count
    tally.mediaGrowths += media.count
    tally.repostGrowths += reposts.count
    tally.linkGrowths += linkKeys.changed(in: batch) { source.post($0) }.count
    tally.repostsLookedUp +=
      reposts.filter { source.post($0)?.repostedPost.map(resolvers.storesOnlyByLookup) == true }
      .count
    tally.quoteGrowths += quotes.count
    tally.quotesLookedUp +=
      quotes.filter { source.post($0)?.quotedPost.map(resolvers.storesOnlyByLookup) == true }.count
    if let anchor = source.readingAnchor?.rowID, let anchorIndex = batch.rowIDs.firstIndex(of: anchor) {
      let above = grown.filter { batch.rowIDs.firstIndex(of: $0).map { $0 < anchorIndex } == true }
      tally.growthsAboveAnchor += above.count
      tally.mediaGrowthsAboveAnchor += above.filter(media.contains).count
      tally.repostGrowthsAboveAnchor += above.filter(reposts.contains).count
      tally.quoteGrowthsAboveAnchor += above.filter(quotes.contains).count
    }
    // Appended: below every row the batch kept (not the gap row); the first batch fills an empty list.
    let inserted = Set(batch.insertedIDs)
    let below = batch.rowIDs.lastIndex { !inserted.contains($0) }.map { batch.rowIDs[($0 + 1)...] } ?? []
    let appended = batch.rowIDs.count == batch.insertedIDs.count ? 0 : below.filter(Self.isPostRow).count
    let scanned =
      batch.filledGaps.contains(HomeTimelineSource.scanRowID)
      ? batch.insertedIDs.filter { scanPosts.contains($0) }.count : 0
    let filled = batch.filledGap == nil ? 0 : batch.insertedIDs.filter(Self.isPostRow).count - scanned
    tally.appended += appended
    tally.filled += filled
    tally.scanned += scanned
    tally.top += batch.insertedIDs.filter(Self.isPostRow).count - late - appended - filled - scanned
  }
}
