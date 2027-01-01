import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode of the local gate.
#if DEBUG
  import CoreGraphics
  import HomeTimeline
  import NostrKit
  import TimelineSpikeKit

  /// The home replay's applied batches: what the probe and the workload log hear of each, and which growths were a
  /// link card's, a media box's, a repost's or a quote card's, and which a tap's reveal.
  extension HomeReplayHarness {
    /// Every applied batch: tells the probe what changed in this frame, logs the workload (like the synthetic gate) and
    /// counts what the trace brought.
    func batchApplied(_ batch: TimelineApplyBatch) {
      noteTokenBatch(batch)
      if batch.changesLayout { probe.noteLayoutChange(rows: batch.layoutChangedRows) }
      probe.noteBatchApplied(requests: batch.requestIDs)
      if probe.isPhaseActive { phaseBatches += 1 }
      let growths = batchGrowths(in: batch)
      let (media, reposts, links, quotes) = (growths.media, growths.reposts, growths.links, growths.quotes)
      count(batch)
      workload.mediaGrowths += media.count
      workload.repostGrowths += reposts.count
      workload.linkGrowths += links.count
      workload.quoteGrowths += quotes.count
      workload.quoteReveals += growths.revealed.count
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
      entry.filledEnd = batch.filledGap.map { batch.end(of: $0).rawValue }
      entry.tapToken = batch.tapToken
      if !growths.mediaFrames.isEmpty { entry.mediaFrames = growths.mediaFrames }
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
      if !quotes.isEmpty {
        entry.quoteGrown = quotes
        grown.quoteBySequence[batchSequence] = Set(quotes)
      }
      if !growths.revealed.isEmpty { entry.quoteRevealed = growths.revealed }
      currentWorkload?.applied.append(entry)
      updateSeed { $0.appliedMutations.append(entry) }
      if let recorder = holdRecorder, !recorder.isClosed {
        recorder.note(batch, sequence: batchSequence, decelerating: decelerating)
      }
    }

    /// The growths `batch` names by kind, each read from its own layout. Every batch keeps the rows' layouts; only
    /// those the trace applied (not a first page's) are classified, so the workload log names exactly the growths the
    /// seed counts.
    private func batchGrowths(in batch: TimelineApplyBatch) -> HomeReplayBatchGrowths {
      let measured = mediaGrown(in: batch)
      let read = HomeReplayBatchGrowths(
        media: measured.grown, mediaFrames: measured.frames, reposts: repostGrown(in: batch),
        links: linkGrown(in: batch), quotes: quoteGrown(in: batch))
      return HomeReplayBatchGrowths(classifying: read, revealed: quoteRevealed(in: batch), firstPage: showingFirstPage)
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

    /// The rows whose height change `batch` declared and whose own quote card drew something else (its note arrived in
    /// place of the small card, went back to it, or changed its media's layout), by id. Then keeps the quote layouts of
    /// the rows it inserted or updated.
    private func quoteGrown(in batch: TimelineApplyBatch) -> [String] {
      guard let source else { return [] }
      func shown(_ id: TimelineRowID) -> HomeQuoteLayout? {
        source.post(id).flatMap { HomeTimelineSource.layout(of: $0).quote }
      }
      let changed = batch.heightChanges.keys.filter { id in
        guard let old = grown.quoteLayouts[id], let new = shown(id) else { return false }
        return new != old
      }
      for id in batch.insertedIDs + Array(batch.updatedIDs) { grown.quoteLayouts[id] = shown(id) }
      for id in batch.removedIDs { grown.quoteLayouts[id] = nil }
      return changed.map(\.rawValue).sorted()
    }

    /// The rows a tap revealed (`revealQuote()`) whose height change `batch` declared and whose card draws the note now,
    /// by id; they are no longer waited for.
    private func quoteRevealed(in batch: TimelineApplyBatch) -> [String] {
      guard let source else { return [] }
      let revealed = revealing.filter { row in
        guard batch.heightChanges.keys.contains(row), let post = source.post(row) else { return false }
        return !Self.coversQuote(post)
      }
      revealing.subtract(revealed)
      return revealed.map(\.rawValue).sorted()
    }

    /// Whether `post`'s row draws a quote card that covers its note (its own, or its reposted note's).
    static func coversQuote(_ post: HomePost) -> Bool {
      let layout = HomeTimelineSource.layout(of: post)
      if layout.quote == .covered { return true }
      guard case .post(let target)? = layout.repost else { return false }
      return target.quote == .covered
    }

    /// The reader taps the reveal button of the first quote card on screen that covers its note, at rest: the card
    /// draws the note, a declared height change of the row. Once per seed.
    func revealQuote() {
      guard let source, let window = probe.window, let viewport, revealedQuotes == 0, revealing.isEmpty,
        listIsAtRest()
      else { return }
      let rows = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: { _ in nil })
        .filter(\.visible).map(\.rowID)
      guard let row = rows.first(where: { id in source.post(id).map(Self.coversQuote) == true }),
        let post = source.post(row)
      else { return }
      revealing.insert(row)
      revealedQuotes += 1
      source.perform(.revealQuote(post.id))
    }

    /// The card of a row `source` shows whose height storing note `id` changes: a repost that waits for it with its
    /// placeholder, or a quote that waits for it with its small card.
    static func growsCard(in source: HomeTimelineSource) -> @MainActor (EventID) -> HomeReplayPreviews.WaitingCard? {
      { [weak source] id in
        guard let source else { return nil }
        for row in source.rowIDs {
          guard let post = source.post(row) else { continue }
          if case .repost(let target, _, nil) = post.body, target == .id(id) { return .repost }
          if post.quote == .id(id), post.quotedPost == nil, post.card?.note == nil { return .quote }
        }
        return nil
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
