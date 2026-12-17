import Foundation

@testable import TimelineSpikeKit

/// A synthetic list for evaluator tests: rows stacked from `top`, observed the way the in-app probe does
/// (on-screen rows with store order and visibility, the pinned top anchor handed over with
/// `AnchorHandoff`, at a batch that changed its height too).
struct TestList {
  static let viewport = ProbeViewport(minY: 100, maxY: 800)
  /// The scroll view's clip: rows outside it are not on screen.
  static let screen = (minY: 0.0, maxY: 900.0)

  /// One frame of the list.
  struct Frame {
    var time: Double
    /// y of row 0's top.
    var top: Double
    var heights: [Double]
    var finger: Double?
    var touching = false
    var delta = 0.0
    /// Rows (by index) whose layout changed in this frame.
    var changed: [Int] = []
    /// Extra offset of every row (a jump of the whole content, e.g. a fault).
    var shift = 0.0
  }

  static func id(_ index: Int) -> TimelineRowID {
    TimelineRowID(String(format: "r%03d", index))
  }

  static func order(of id: TimelineRowID) -> Int {
    Int(id.rawValue.dropFirst()) ?? -1
  }

  static func rows(_ frame: Frame) -> [RowObservation] {
    var y = frame.top + frame.shift
    var rows: [RowObservation] = []
    for (index, height) in frame.heights.enumerated() {
      defer { y += height }
      guard y + height > screen.minY, y < screen.maxY else { continue }
      rows.append(
        RowObservation(
          rowID: id(index), minY: y, height: height, order: index,
          visible: viewport.isVisible(minY: y, height: height)))
    }
    return rows
  }

  /// Samples as the probe takes them (`scroll`: the anchor may be handed over).
  static func samples(_ frames: [Frame], scroll: Bool, frameNumbers: [Int]? = nil) -> [ProbeSample] {
    var pinned: TimelineRowID?
    var pinnedIDs: [TimelineRowID] = []
    var pending = false
    var result: [ProbeSample] = []
    for (number, frame) in frames.enumerated() {
      let rows = rows(frame)
      let batch = !frame.changed.isEmpty
      let probe = ProbeSample(
        timestamp: frame.time, topAnchor: nil, heightChangeApplied: batch, rows: rows,
        changedRows: frame.changed.map(id), batchApplied: batch)
      if pinned == nil || (pending && scroll) {
        pending = false
        if let next = AnchorHandoff.successor(in: probe, viewport: viewport), next != pinned {
          pinned = next
          pinnedIDs.append(next)
        }
      } else if scroll, let current = pinned, let previous = result.last,
        let next = AnchorHandoff.batchSuccessor(of: current, previous: previous, sample: probe, viewport: viewport)
      {
        pinned = next
        pinnedIDs.append(next)
      }
      let observed = rows.first { $0.rowID == pinned }
      let anchor = pinned.map {
        AnchorObservation(rowID: $0, minY: observed?.minY, height: observed?.height ?? 0)
      }
      if scroll && AnchorHandoff.allowsHandoff(after: anchor, viewport: viewport) { pending = true }
      let orders = pinnedIDs.map { id in RowOrder(rowID: id, order: order(of: id)) }
      result.append(
        ProbeSample(
          timestamp: frame.time, topAnchor: anchor, intendedScrollDelta: frame.delta, fingerY: frame.finger,
          heightChangeApplied: batch, frame: frameNumbers?[number] ?? number, touching: frame.touching, rows: rows,
          changedRows: frame.changed.map(id), changedOrders: frame.changed, anchorOrders: orders, batchApplied: batch))
    }
    return result
  }

  /// Drag and fling records get the commit right before the touch-down (`preTouchSample`): the rows of
  /// sample 0 one frame earlier, unless `preTouch` is false.
  static func record(
    _ kind: ProbePhaseKind, _ samples: [ProbeSample], gesture: GestureRecord? = nil, liftIndex: Int? = nil,
    decay: Double? = nil, expected: Int? = nil, saved: Double? = nil, preTouch: Bool = true
  ) -> ProbePhaseRecord {
    let touched = kind == .drag || kind == .fling
    return ProbePhaseRecord(
      stepIndex: 3, kind: kind, checksSecondaryAnchor: false, viewport: viewport,
      expectedFrames: expected ?? samples.count, samples: samples, savedAnchorMinY: saved,
      decayPerMillisecond: decay, gesture: gesture, liftIndex: liftIndex,
      preTouchSample: touched && preTouch ? samples.first.map(preTouchSample(before:)) : nil)
  }

  /// The idle commit right before `first`, showing the same rows.
  static func preTouchSample(before first: ProbeSample) -> ProbeSample {
    ProbeSample(timestamp: first.timestamp - frameSeconds, topAnchor: nil, frame: first.frame - 1, rows: first.rows)
  }

  static func evaluate(_ record: ProbePhaseRecord) -> ProbePhaseResult {
    DeviationEvaluator().evaluate(seed: 11, phase: record)
  }

  static let frameSeconds = 1.0 / 60

  /// Pixel alignment on a 3x screen.
  static func aligned(_ value: Double) -> Double {
    (value * 3).rounded() / 3
  }
}

extension ProbeSample {
  /// `sample` as a report that did not log its batch flag decodes it: the key left out, or `null`.
  static func unlogged(_ sample: ProbeSample, null: Bool) throws -> ProbeSample {
    let encoded = try JSONEncoder().encode(sample)
    var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
    object["batchApplied"] = null ? NSNull() : nil
    return try JSONDecoder().decode(ProbeSample.self, from: JSONSerialization.data(withJSONObject: object))
  }
}

extension ProbePhaseResult {
  var reasons: [ProbeFailureReason] { failures.map(\.reason) }
  var inconclusiveReasons: [ProbeFailureReason] { inconclusive.map(\.reason) }
  var maxDeviationExceeded: Double {
    failures.compactMap { failure -> Double? in
      if case .deviationExceeded(let points) = failure.reason { points } else { nil }
    }.max() ?? 0
  }
}

/// A real drag or fling as UIScrollView performs it (measured on CI): the finger touches down, the pan
/// begins once the finger travelled past `FingerLock.panHysteresis`, the content follows at the
/// hysteresis behind the finger; for a fling the finger lifts at speed and the content decelerates from
/// the lift sample with `decay` per millisecond.
struct TestGesture {
  var touchDown = 600.0
  /// Finger step per frame (negative: upwards, content scrolls up).
  var step = -12.0
  var stillFrames = 3
  var movingFrames = 20
  var lift = true
  var decay = 0.998
  var decelerationFrames = 150
  var heights = Array(repeating: 100.0, count: 120)
  /// Row 0's top before the gesture. 50 pt into a 100 pt row, so the replays' changes (sample 43 and after)
  /// land between two anchor handoffs under rule R6, which hands the anchor over at every row (the rule
  /// before it skipped the row containing the ruler, every second row); motion and pixel alignment are
  /// unchanged by the shift.
  var startTop = -1_950.0
  /// Frames the pan begins after the finger passed `FingerLock.panHysteresis` (a late UIKit pan begin,
  /// `LatePanBegin`); the content then follows the finger's travel since the pan began.
  var panDelayFrames = 0
  /// Interval between frames (seconds).
  var frameSeconds = TestList.frameSeconds

  struct Built {
    var frames: [TestList.Frame]
    var gesture: GestureRecord
    var liftIndex: Int?
    /// Fling: row 0's unaligned top at the lift, the lift time and the initial velocity (points per ms).
    var liftTop = 0.0
    var liftTime = 0.0
    var velocity = 0.0
    var decay = 1.0

    /// Fling: row 0's top on the deceleration at `time` (unaligned).
    func decelerationTop(at time: Double) -> Double {
      liftTop + velocity * FlingJudge.decayShape(elapsedMs: (time - liftTime) * 1_000, decay: decay)
    }

    /// The lift sample (0 for a drag without a lift).
    var lift: Int { liftIndex ?? 0 }
  }

  func build() -> Built {
    var frames: [TestList.Frame] = []
    var gesture = GestureRecord()
    gesture.touchDownFingerY = touchDown
    var finger = touchDown
    var top = startTop
    var time = 0.0
    var passed: Int?
    let contentDisplacement = { (finger: Double) -> Double in
      guard gesture.panBegan else { return 0 }
      guard self.panDelayFrames > 0, let pan = gesture.panBeganFingerY else {
        return FingerLock.followedDisplacement(travel: finger - self.touchDown)
      }
      return finger - pan
    }
    for index in 0..<(stillFrames + movingFrames) {
      if index >= stillFrames { finger += step }
      let travel = finger - touchDown
      if abs(travel) > FingerLock.panHysteresis && passed == nil { passed = index }
      if let passed, index >= passed + panDelayFrames, !gesture.panBegan {
        gesture.panBegan = true
        gesture.panBeganFingerY = finger
        gesture.panBeganFrame = index
      }
      let displacement = contentDisplacement(finger)
      frames.append(
        TestList.Frame(
          time: time, top: TestList.aligned(startTop + displacement), heights: heights, finger: finger,
          touching: true))
      top = startTop + displacement
      time += frameSeconds
    }
    guard lift else { return Built(frames: frames, gesture: gesture, liftIndex: nil) }
    // Lift: the last finger step is still followed; then exponential decay from the lift sample.
    finger += step / 2
    top = startTop + contentDisplacement(finger)
    let liftIndex = frames.count
    let liftTime = time
    gesture.liftFrame = liftIndex
    gesture.liftFingerY = finger
    gesture.liftTime = liftTime - 0.006
    let velocity = step / (frameSeconds * 1_000)
    for index in 0...decelerationFrames {
      let elapsed = Double(index) * frameSeconds * 1_000
      let y = top + velocity * FlingJudge.decayShape(elapsedMs: elapsed, decay: decay)
      frames.append(
        TestList.Frame(time: liftTime + elapsed / 1_000, top: TestList.aligned(y), heights: heights, finger: finger))
    }
    return Built(
      frames: frames, gesture: gesture, liftIndex: liftIndex, liftTop: top, liftTime: liftTime, velocity: velocity,
      decay: decay)
  }
}
