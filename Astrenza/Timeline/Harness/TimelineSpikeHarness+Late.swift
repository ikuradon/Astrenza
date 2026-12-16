import TimelineSources
import TimelineSpikeKit
import UIKit

/// The last resolves step's late exercise (rule R11, `ScenarioStep.lateExercise`): each change resolves against
/// the pinned top anchor when it fires. Requirements, re-derived by `spike-report.py --strict-candidate` from the
/// dumped samples: one far off screen applied at once (presented within `lateApplySamples` samples of its queued
/// sample, its row in no sample before the one presenting it, and the batch inserted or removed it); one on
/// screen waited to the phase end (no sample presents it, and its position is on screen in every sample: the
/// removed row, or the row below the insert's position).
extension TimelineSpikeHarness {
  /// "Applied at once": presented within this many samples of the sample count when it was queued (the store
  /// releases it in the tick that queues it; the list presents it in the next update). Matches
  /// `LATE_APPLY_SAMPLES` in `spike-report.py`.
  static let lateApplySamples = 3

  func lateChange(_ change: LateChange, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) {
    guard let (mutation, row) = lateMutation(change, store: store) else {
      workload.inconclusive.append("late change \(change.kind) at \(change.target): no eligible row")
      return
    }
    let request = makeRequestID()
    let queuedSample = probe.activeSampleCount
    store.enqueue(mutation, request: request)
    let count: Int?
    if case .insertLate(_, let inserted) = mutation { count = inserted } else { count = nil }
    workload.request(
      SpikeRequestedMutation(
        step: step.index, offset: change.offset, kind: count == nil ? "lateRemove" : "lateInsert",
        rowID: row.rawValue, points: count.map(Double.init), request: request, sample: queuedSample))
    let label = count == nil ? "late removal of \(row.rawValue)" : "late insert below \(row.rawValue)"
    if change.isOnScreen {
      workload.require("\(label) on screen (request \(request)) waited to the phase end") { record in
        let entry = store.lateLog.entry(request)
        return entry?.waitedOnScreen == true && entry?.endedAt == nil && !Self.presented(request, in: record)
          && Self.positionShown(row, insert: count != nil, in: record)
      }
    } else {
      workload.require("\(label) off screen (request \(request)) applied at once") { record in
        guard let entry = store.lateLog.entry(request), entry.reason == .offScreen, !entry.waitedOnScreen,
          entry.endedAt == entry.queuedAt,
          let applied = record.samples.firstIndex(where: { $0.appliedRequests.contains(request) }),
          (queuedSample...(queuedSample + Self.lateApplySamples)).contains(applied)
        else { return false }
        let batch = workload.applied.contains { batch in
          batch.requests.contains(request)
            && (count.map { batch.inserted.count >= $0 } ?? batch.removed.contains(row.rawValue))
        }
        let unseen = record.samples[...applied].allSatisfy { sample in !sample.rows.contains { $0.rowID == row } }
        return batch && unseen
      }
    }
  }

  /// The position is on screen in every sample: a removed row is on screen; an insert's row is on screen with a
  /// row below its bottom on screen too (sample rows are the rows inside the list's bounds).
  static func positionShown(_ row: TimelineRowID, insert: Bool, in record: ProbePhaseRecord) -> Bool {
    !record.samples.isEmpty
      && record.samples.allSatisfy { sample in
        guard let shown = sample.rows.first(where: { $0.rowID == row }) else { return false }
        return !insert || sample.rows.contains { $0.minY >= shown.minY + shown.height - 0.5 }
      }
  }

  /// The mutation and its row: an insert below the target row, a removal of it. A far target must be off screen
  /// (no marker of it on screen). An on-screen insert's position (its row's bottom) must be inside the viewport:
  /// the row of the drawn rank, else the first visible row below the top anchor whose bottom is, else the top
  /// anchor.
  private func lateMutation(_ change: LateChange, store: TimelineStore) -> (TimelineMutation, TimelineRowID)? {
    guard let window = probe.window, let viewport else { return nil }
    let row: TimelineRowID?
    switch (change.kind, change.target) {
    case (.insert, .visibleBelowTopAnchor(let rank)):
      let bottom = Double(viewport.maxY) - 1
      let frames = ProbeGeometry.rowFrames(in: window, viewport: viewport)
      let candidates =
        ([rank] + (0..<rank)).compactMap { resolve(.visibleBelowTopAnchor(rank: $0), in: store) }
        + [probe.pinnedTopID].compactMap { $0 }
      row = candidates.first { id in frames.contains { $0.rowID == id && $0.minY + $0.height < bottom } }
    case (_, .visibleBelowTopAnchor):
      row = resolve(change.target, in: store)
    default:
      row = resolve(change.target, in: store).flatMap { ProbeGeometry.onScreen($0, in: window).isEmpty ? $0 : nil }
    }
    guard let row else { return nil }
    switch change.kind {
    case .insert(let count): return (.insertLate(after: row, count: count), row)
    case .removal: return (.removeLate(row), row)
    }
  }

  /// The late changes applied in this seed, in the order they applied (by the time they ended, then in arrival
  /// order), for the relaunch to replay after the other structural mutations (they all came earlier). Read from
  /// the seed's requested mutations (row and count) and the store's late log.
  func appliedLateRecords(_ store: TimelineStore) -> [SpikeMutationRecord] {
    let requested = report.seeds.last?.requestedMutations ?? []
    let applied = store.lateLog.entries.enumerated().filter {
      $0.element.endedAt != nil && $0.element.reason != .dropped
    }
    return applied.sorted { ($0.element.endedAt ?? 0, $0.offset) < ($1.element.endedAt ?? 0, $1.offset) }
      .compactMap { _, entry in
        guard let mutation = requested.first(where: { $0.request == entry.request }), let row = mutation.rowID
        else { return nil }
        switch mutation.kind {
        case "lateInsert": return SpikeMutationRecord(kind: .insertLate, count: Int(mutation.points ?? 0), rowID: row)
        case "lateRemove": return SpikeMutationRecord(kind: .removeLate, count: 0, rowID: row)
        default: return nil
        }
      }
  }
}
