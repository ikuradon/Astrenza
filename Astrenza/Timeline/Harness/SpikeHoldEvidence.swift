import Foundation
import TimelineSources

/// Fling: the momentum hold's events in one phase (plan 4.5 c), taken when the probe closed the phase. Items
/// are held changes (a growth resolve, a resolve that changes its row's layout, a growth or expand mutation of one
/// row, a top insert, a gap load), so background resolves count. The phase fails when an item was released while the list decelerated, was still
/// held at the phase's last sample, a release was not presented in the phase, rows were inserted or removed
/// while the list decelerated, or a wait before the closure timed out (`SpikeHoldFailure`);
/// `scripts/check_hold.py` re-derives the verdict from this record, the workload log and the samples.
struct SpikeHoldEvidence: Codable, Sendable, Equatable {
  /// Items held during the phase (`items.count`).
  var held = 0
  /// Items released during the phase (the items of `releases`).
  var released = 0
  /// Of those, released while the list was decelerating with no finger on it.
  var releasedWhileDecelerating = 0
  /// Items still held when the probe closed the phase (`pending.count`).
  var pendingAtEnd = 0
  /// Per release: the sample that presented it (-1 when none did) and why the list released it
  /// (`GrowthHoldRelease`: stopped, touch; perFrame only for the mutant, detached when the list went away).
  var releaseSamples: [Int] = []
  var releaseReasons: [String] = []
  /// Every item held in the phase.
  var items: [SpikeHeldItem] = []
  /// Every release in the phase, in order.
  var releases: [SpikeHoldRelease] = []
  /// Numbers of the items still held at the closure.
  var pending: [Int] = []
  /// The phase's hold exercise and the release (index into `releases`) that applied it.
  var exercise: SpikeHoldExercise?
  /// The phase's insert exercise and the release that applied it.
  var insertExercise: SpikeInsertExercise?
  /// Sequences (`SpikeAppliedMutation.batch`) of batches that inserted or removed rows while the list
  /// decelerated (none when every top insert and gap load was held).
  var structureWhileDecelerating: [Int] = []
  var waits = HoldWaits()

  init(items: [SpikeHeldItem], releases: [SpikeHoldRelease], pending: [Int], waits: HoldWaits) {
    self.items = items
    self.releases = releases
    self.pending = pending
    self.waits = waits
    held = items.count
    released = releases.reduce(0) { $0 + $1.items.count }
    releasedWhileDecelerating = releases.filter { $0.decelerating && !$0.tracking }.reduce(0) { $0 + $1.items.count }
    pendingAtEnd = pending.count
    releaseSamples = releases.map { $0.sample ?? -1 }
    releaseReasons = releases.map(\.reason)
  }

  /// The phase's failures on this evidence.
  func failures(label: String) -> [String] {
    var failures: [String] = []
    if !waits.listStopped {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdListNotStopped.rawValue)(the list still decelerated "
          + "\(TimelineSpikeHarness.holdStopTimeout) s after the fling's motion ended)")
    }
    if releasedWhileDecelerating > 0 {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleasedWhileDecelerating.rawValue)(items: \(releasedWhileDecelerating), "
          + "releases at samples \(releaseSamples) \(releaseReasons))")
    }
    if pendingAtEnd > 0 || !waits.drained {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdNotDrained.rawValue)(pending: \(pendingAtEnd), list stopped: "
          + "\(waits.listStopped))")
    }
    if !structureWhileDecelerating.isEmpty {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdStructureWhileDecelerating.rawValue)(batches "
          + "\(structureWhileDecelerating) inserted or removed rows while the list decelerated)")
    }
    let unpresented = releases.filter { $0.sample == nil || $0.batch == nil }
    if !unpresented.isEmpty {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleaseNotPresented.rawValue)(\(unpresented.count) of \(releases.count) "
          + "releases without a presenting sample or batch)")
    }
    if !waits.releaseSettled {
      failures.append(
        "\(label): \(SpikeHoldFailure.holdReleaseNotSettled.rawValue)(the release's commits were not sampled "
          + "within \(TimelineSpikeHarness.holdSettleTimeout) s)")
    }
    return failures
  }
}

/// One held change.
struct SpikeHeldItem: Codable, Sendable, Equatable {
  /// Number of the item in the store's hold log (`GrowthHoldLog.Item.item`).
  let item: Int
  let row: String
  /// resolve, growth, expand, layout (a resolve that changes its row's layout), insert (a top insert; its row is
  /// empty) or gapLoad (its row is the gap).
  let kind: String
  /// Announced growth in points (`nil` for expand, layout, insert and gapLoad).
  let points: Double?
  /// Rows an insert or gap load inserts (`nil` for the others).
  let count: Int?
  let request: Int?

  init(_ item: GrowthHoldLog.Item) {
    self.item = item.item
    row = item.rowID.rawValue
    kind = item.kind.rawValue
    points = item.points
    count = item.count
    request = item.request
  }
}

/// One release: why, the list's scroll state at that moment, the items it applied, the batch that applied
/// them and the sample that presented it.
struct SpikeHoldRelease: Codable, Sendable, Equatable {
  /// The sample that presents the release (`frame`: the UI update the batch was applied in).
  struct Presentation: Codable, Sendable, Equatable {
    let sample: Int
    let frame: Int
  }

  /// The applied batch: its sequence number in the seed (`SpikeAppliedMutation.batch`), the rows whose layout
  /// it changed, and its tagged requests.
  struct Batch: Codable, Sendable, Equatable {
    let sequence: Int
    let rows: [String]
    let requests: [Int]
  }

  let reason: String
  /// Captured when the list released the items.
  let decelerating: Bool
  let tracking: Bool
  let items: [Int]
  /// Rows of the released items, in item order.
  let rows: [String]
  let requests: [Int]
  let sample: Int?
  let frame: Int?
  let batch: Batch?

  init(_ release: GrowthHoldLog.Release, presentation: Presentation?, batch: Batch?) {
    reason = release.reason.rawValue
    decelerating = release.state.decelerating
    tracking = release.state.tracking
    items = release.items
    rows = release.rowIDs.map(\.rawValue)
    requests = release.requests
    sample = presentation?.sample
    frame = presentation?.frame
    self.batch = batch
  }
}

/// The phase's hold exercise: the tagged growth, the item the list held for it, and the release that applied it.
struct SpikeHoldExercise: Codable, Sendable, Equatable {
  let request: Int
  let row: String
  let points: Double
  let item: Int?
  /// Index into `SpikeHoldEvidence.releases`.
  let release: Int?
}

/// The phase's insert exercise: the tagged top insert, the item the list held for it, and the release that
/// applied it.
struct SpikeInsertExercise: Codable, Sendable, Equatable {
  let request: Int
  let count: Int
  let item: Int?
  /// Index into `SpikeHoldEvidence.releases`.
  let release: Int?
}

/// Why a fling phase failed on its hold evidence.
enum SpikeHoldFailure: String, Sendable {
  /// Held growth was applied while the list still decelerated (the hold did not last the momentum).
  case holdReleasedWhileDecelerating
  /// Held growth was still pending when the phase closed, 2 s after the list stopped.
  case holdNotDrained
  /// The list did not stop decelerating within 5 s after the fling's motion ended.
  case holdListNotStopped
  /// A release was not presented by a sample of the phase or not applied by a recorded batch.
  case holdReleaseNotPresented
  /// The release's commits were not sampled within 1 s.
  case holdReleaseNotSettled
  /// A batch inserted or removed rows (a top insert, a gap load) while the list decelerated.
  case holdStructureWhileDecelerating
}
