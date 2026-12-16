import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import TimelineSpikeKit

  /// The home replay's applied batches: what the probe and the workload log hear of each, and which growths were a
  /// media box's.
  extension HomeReplayHarness {
    /// Every applied batch: tells the probe what changed in this frame, logs the workload (like the synthetic gate) and
    /// counts what the trace brought.
    func batchApplied(_ batch: TimelineApplyBatch) {
      if batch.changesLayout { probe.noteLayoutChange(rows: batch.layoutChangedRows) }
      probe.noteBatchApplied(requests: batch.requestIDs)
      if probe.isPhaseActive { phaseBatches += 1 }
      let media = mediaGrown(in: batch)
      count(batch)
      if !showingFirstPage { workload.mediaGrowths += media.count }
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
      if !media.isEmpty {
        entry.mediaGrown = media
        mediaGrownBySequence[batchSequence] = Set(media)
      }
      currentWorkload?.applied.append(entry)
      updateSeed { $0.appliedMutations.append(entry) }
      if let recorder = holdRecorder, !recorder.isClosed {
        recorder.note(batch, sequence: batchSequence, decelerating: decelerating)
      }
    }

    /// The rows whose height change `batch` declared and whose media layout it changed (a single picture that learned
    /// its size, not a link card), by id; then keeps the media layouts of the rows it inserted or updated.
    private func mediaGrown(in batch: TimelineApplyBatch) -> [String] {
      guard let source else { return [] }
      let grown = batch.heightChanges.keys.filter { id in
        guard let old = mediaLayouts[id], let post = source.post(id) else { return false }
        return HomeTimelineSource.layout(of: post).media != old
      }
      for id in batch.insertedIDs + Array(batch.updatedIDs) {
        mediaLayouts[id] = source.post(id).flatMap { HomeTimelineSource.layout(of: $0).media }
      }
      for id in batch.removedIDs { mediaLayouts[id] = nil }
      return grown.map(\.rawValue).sorted()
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

    /// The layout items of a fling's hold evidence whose release batch grew their row's media box.
    func heldMediaGrowths(_ evidence: SpikeHoldEvidence?) -> Int {
      guard let evidence else { return 0 }
      return evidence.items.filter { item in
        item.kind == GrowthHoldItemKind.layout.rawValue
          && evidence.releases.contains { release in
            guard release.items.contains(item.item), let batch = release.batch else { return false }
            return mediaGrownBySequence[batch.sequence]?.contains(item.row) == true
          }
      }.count
    }
  }
#endif
