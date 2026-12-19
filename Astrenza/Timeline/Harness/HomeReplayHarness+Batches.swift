import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode of the local gate.
#if DEBUG
  import CoreGraphics
  import HomeTimeline
  import NostrKit
  import TimelineSpikeKit

  /// The home replay's applied batches: what the probe and the workload log hear of each, and which growths were a
  /// link card's, a media box's or a repost's.
  extension HomeReplayHarness {
    /// Every applied batch: tells the probe what changed in this frame, logs the workload (like the synthetic gate) and
    /// counts what the trace brought.
    func batchApplied(_ batch: TimelineApplyBatch) {
      if batch.changesLayout { probe.noteLayoutChange(rows: batch.layoutChangedRows) }
      probe.noteBatchApplied(requests: batch.requestIDs)
      if probe.isPhaseActive { phaseBatches += 1 }
      // Every batch keeps the rows' layouts; only those the trace applied (not a first page's) are classified, so the
      // workload log names exactly the growths the seed counts.
      let measured = mediaGrown(in: batch)
      let (media, frames) = showingFirstPage ? ([], [:]) : measured
      let reposts = repostGrown(in: batch).filter { _ in !showingFirstPage }
      let links = linkGrown(in: batch).filter { _ in !showingFirstPage }
      count(batch)
      workload.mediaGrowths += media.count
      workload.repostGrowths += reposts.count
      workload.linkGrowths += links.count
      guard batch.changesLayout || !batch.requestIDs.isEmpty else { return }
      batchSequence += 1
      let decelerating = source?.growthHold?.isDecelerating == true
      var entry = SpikeAppliedMutation(
        batch: batchSequence, frame: probe.updateIndex + 1, step: report.currentStep,
        sample: probe.isPhaseActive ? probe.activeSampleCount : nil, inserted: batch.insertedIDs.map(\.rawValue),
        removed: batch.removedIDs.map(\.rawValue),
        heightChanges: Dictionary(uniqueKeysWithValues: batch.heightChanges.map { ($0.key.rawValue, $0.value) }),
        scroll: Double(batch.scrollDelta), requests: batch.requestIDs, filledGap: batch.filledGap?.rawValue,
        decelerating: decelerating)
      if !frames.isEmpty { entry.mediaFrames = frames }
      if !media.isEmpty {
        entry.mediaGrown = media
        grown.mediaBySequence[batchSequence] = Set(media)
      }
      if !reposts.isEmpty {
        entry.repostGrown = reposts
        grown.repostBySequence[batchSequence] = Set(reposts)
      }
      if !links.isEmpty {
        entry.linkGrown = links
        grown.linkBySequence[batchSequence] = Set(links)
      }
      currentWorkload?.applied.append(entry)
      updateSeed { $0.appliedMutations.append(entry) }
      if let recorder = holdRecorder, !recorder.isClosed {
        recorder.note(batch, sequence: batchSequence, decelerating: decelerating)
      }
    }

    /// The rows whose height change `batch` declared and whose media layout it changed (a single picture that learned
    /// its size, not a link card), by id: those whose media frame changed its height, and every one with its frame's
    /// height before and after (a picture at most the cap's aspect changes only its box's width). Then keeps the media
    /// layouts of the rows it inserted or updated.
    private func mediaGrown(in batch: TimelineApplyBatch) -> (grown: [String], frames: [String: [Double]]) {
      guard let source else { return ([], [:]) }
      func shown(_ id: TimelineRowID) -> (key: HomeMediaLayout, height: CGFloat)? {
        guard let post = source.post(id), let key = HomeTimelineSource.layout(of: post).media,
          let height = HomeMediaGeometry.columnHeight(of: post)
        else { return nil }
        return (key, height)
      }
      var frames: [String: [Double]] = [:]
      for id in batch.heightChanges.keys {
        guard let old = grown.mediaLayouts[id], let new = shown(id), new.key != old.key else { continue }
        frames[id.rawValue] = [Double(old.height), Double(new.height)]
      }
      for id in batch.insertedIDs + Array(batch.updatedIDs) { grown.mediaLayouts[id] = shown(id) }
      for id in batch.removedIDs { grown.mediaLayouts[id] = nil }
      return (frames.filter { $0.value[0] != $0.value[1] }.keys.sorted(), frames)
    }

    /// The rows whose height change `batch` declared and whose repost layout it changed (a target that arrived in place
    /// of the placeholder, went back to it, or changed its own layout), by id. Then keeps the repost layouts of the
    /// rows it inserted or updated.
    private func repostGrown(in batch: TimelineApplyBatch) -> [String] {
      guard let source else { return [] }
      func shown(_ id: TimelineRowID) -> HomeRepostLayout? {
        source.post(id).flatMap { HomeTimelineSource.layout(of: $0).repost }
      }
      let changed = batch.heightChanges.keys.filter { id in
        guard let old = grown.repostLayouts[id], let new = shown(id) else { return false }
        return new != old
      }
      for id in batch.insertedIDs + Array(batch.updatedIDs) { grown.repostLayouts[id] = shown(id) }
      for id in batch.removedIDs { grown.repostLayouts[id] = nil }
      return changed.map(\.rawValue).sorted()
    }

    /// The rows whose height change `batch` declared and whose link card changed its layout (`HomeLinkCardLayout`: its
    /// page's preview, then its picture's aspect), by id: a link card's growth, read from the card the row showed and
    /// the one it shows now, never from what the other classes leave over (a release that measures a row whose layout
    /// came back, or a box that changed only its width, declares a change that is no link card's). Then keeps the link
    /// layouts of the rows it inserted or updated.
    private func linkGrown(in batch: TimelineApplyBatch) -> [String] {
      guard let source else { return [] }
      func shown(_ id: TimelineRowID) -> HomeLinkCardLayout? {
        source.post(id).flatMap { HomeTimelineSource.layout(of: $0).link }
      }
      let changed = batch.heightChanges.keys.filter { id in
        guard let old = grown.linkLayouts[id], let new = shown(id) else { return false }
        return new != old
      }
      for id in batch.insertedIDs + Array(batch.updatedIDs) { grown.linkLayouts[id] = shown(id) }
      for id in batch.removedIDs { grown.linkLayouts[id] = nil }
      return changed.map(\.rawValue).sorted()
    }

    /// Whether storing note `id` changes the height of a row `source` shows: a repost that waits for it with its
    /// placeholder.
    static func growsRepost(in source: HomeTimelineSource) -> @MainActor (EventID) -> Bool {
      { [weak source] id in
        guard let source else { return false }
        return source.rowIDs.contains { row in
          guard case .repost(let target?, _, nil)? = source.post(row)?.body else { return false }
          return target == id
        }
      }
    }

    /// Whether a picture size for `url` changes the height of a box `source` shows: a single picture without `dim`
    /// (`HomePost.learningMediaURL`) not under a content warning.
    static func growsBox(in source: HomeTimelineSource) -> @MainActor (String) -> Bool {
      { [weak source] url in
        guard let source else { return false }
        return source.rowIDs.contains { id in
          source.post(id).map { $0.learningMediaURL == url && $0.mediaLayout != nil } ?? false
        }
      }
    }

    /// The layout items of a fling's hold evidence whose release batch names their row in `grown` (by the logged
    /// batch's sequence: one of `HomeReplayGrowthLog`'s lists).
    func heldGrowths(_ evidence: SpikeHoldEvidence?, grown: [Int: Set<String>]) -> Int {
      guard let evidence else { return 0 }
      return evidence.items.filter { item in
        item.kind == GrowthHoldItemKind.layout.rawValue
          && evidence.releases.contains { release in
            guard release.items.contains(item.item), let batch = release.batch else { return false }
            return grown[batch.sequence]?.contains(item.row) == true
          }
      }.count
    }
  }
#endif
