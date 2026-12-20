import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import Foundation
  import TimelineSpikeKit

  /// The hold events of one fling phase (attempt) of the home source, closed by the probe when it closes the phase:
  /// the evidence is the source's hold log and held items at that moment (`SpikeHoldEvidence`, as in the synthetic
  /// gate's `HoldRecorder`).
  @MainActor
  final class HomeHoldRecorder {
    let source: HomeTimelineSource
    /// The source's hold log when the phase (attempt) started.
    let start: GrowthHoldLog
    /// Per release (by its source tick): the sample that presents it, and the batch that applies it.
    var presentations: [Double: SpikeHoldRelease.Presentation] = [:]
    var batches: [Double: SpikeHoldRelease.Batch] = [:]
    /// Sequences of batches that inserted or removed rows while the list decelerated.
    var structureWhileDecelerating: [Int] = []
    /// Rows the phase's release batches inserted.
    private(set) var releasedInserts: Set<TimelineRowID> = []
    /// The spare top insert the attempt stored in its coast (`HomeReplayCoast`): the held insert it must release.
    var spare: TimelineRowID?
    private(set) var evidence: SpikeHoldEvidence?
    var isClosed: Bool { evidence != nil }

    init(source: HomeTimelineSource) {
      self.source = source
      start = source.changes.holdLog
    }

    /// The list holds a top insert of this phase now.
    var holdsInsert: Bool { source.changes.holdLog.items.count > start.items.count }

    /// Top inserts held in the phase and applied by a presented release batch.
    var releasedHeldInserts: Int {
      guard let evidence else { return 0 }
      let inserts = Set(evidence.items.filter { $0.kind == GrowthHoldItemKind.insert.rawValue }.map(\.item))
      return evidence.releases.filter { $0.batch != nil && $0.sample != nil }
        .flatMap(\.items).filter(inserts.contains).count
    }

    var releasedHeldInsert: Bool { releasedHeldInserts > 0 && spare.map(releasedInserts.contains) != false }

    /// An applied batch, numbered `sequence` in the workload log. The batch built in a release's tick (same time)
    /// applies the released items.
    func note(_ batch: TimelineApplyBatch, sequence: Int, decelerating: Bool) {
      if presentations[batch.time] != nil, batch.changesLayout {
        batches[batch.time] = SpikeHoldRelease.Batch(
          sequence: sequence, rows: batch.layoutChangedRows.map(\.rawValue), requests: batch.requestIDs)
        releasedInserts.formUnion(batch.insertedIDs)
      }
      if (!batch.insertedIDs.isEmpty || !batch.removedIDs.isEmpty) && decelerating {
        structureWhileDecelerating.append(sequence)
      }
    }

    /// Takes the evidence at the probe's phase closure and adds the phase's hold failures to `workload`.
    func close(waits: HoldWaits, workload: PhaseWorkload, label: String) {
      guard evidence == nil else { return }
      let log = source.changes.holdLog
      let items = log.items.dropFirst(start.items.count).map(SpikeHeldItem.init)
      let releases = log.releases.dropFirst(start.releases.count).map { release in
        SpikeHoldRelease(release, presentation: presentations[release.time], batch: batches[release.time])
      }
      var evidence = SpikeHoldEvidence(
        items: items, releases: releases, pending: source.changes.held.map(\.item), waits: waits)
      evidence.structureWhileDecelerating = structureWhileDecelerating
      self.evidence = evidence
      workload.failures += evidence.failures(label: label)
    }
  }
#endif
