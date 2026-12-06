import Foundation

/// Finger lock of a real drag: while the finger is down, `anchor.minY - fingerY` stays constant.
///
/// A scroll view starts moving its content only after the finger has passed the system touch slop, and
/// the content then lags the finger by that slop (it does not jump to catch up). So the lock offset is
/// taken at the first sample in which the anchor has moved, not at the first finger move. Before that
/// sample the anchor must be still; in that sample it may move at most as far as the finger moved since
/// the previous sample, in the same direction (anything more is a jump, reported as `leadExcess`). The
/// content must start following within `maximumSlop` points of finger travel.
///
/// Shared by `DeviationEvaluator` and the in-app probe's re-pick prediction, so both use the same rule.
public struct FingerLock: Sendable, Equatable {
  /// Finger travel after which a still anchor means the content is not following the finger.
  public static let maximumSlop = 40.0
  /// Anchor movement below this counts as still (positions are pixel aligned).
  static let stillTolerance = 0.01

  public enum Update: Sendable, Equatable {
    /// The content has not started following the finger yet; `fingerTravel` since touch-down.
    case waiting(fingerTravel: Double)
    /// The content started following in this sample. `leadExcess` is how far the anchor moved beyond
    /// the finger's movement since the previous sample (0 when it moved no further than the finger).
    case locked(leadExcess: Double)
    /// Locked: the anchor should be at `predictedY`.
    case tracking(predictedY: Double)
  }

  /// `anchor.minY - fingerY` once locked.
  public private(set) var offset: Double?
  private var startFinger: Double?
  private var startMinY: Double?
  private var previousFinger: Double?
  /// The content has been seen following the finger (survives a re-pick).
  private var following = false

  public init() {}

  /// The predicted anchor minY for `fingerY`, once locked.
  public func predictedY(fingerY: Double) -> Double? {
    offset.map { fingerY + $0 }
  }

  /// Feeds the pinned anchor's minY and the finger y of one sample.
  public mutating func update(minY: Double, fingerY: Double) -> Update {
    defer { previousFinger = fingerY }
    if let offset {
      return .tracking(predictedY: fingerY + offset)
    }
    if following {
      // Re-picked while scrolling: lock the new anchor where it is.
      offset = minY - fingerY
      return .locked(leadExcess: 0)
    }
    guard let startFinger, let startMinY else {
      self.startFinger = startFinger ?? fingerY
      self.startMinY = minY
      return .waiting(fingerTravel: fingerY - (startFinger ?? fingerY))
    }
    let anchorMove = minY - startMinY
    guard abs(anchorMove) > Self.stillTolerance else {
      return .waiting(fingerTravel: fingerY - startFinger)
    }
    let fingerStep = fingerY - (previousFinger ?? startFinger)
    let leadExcess =
      anchorMove * fingerStep > 0 ? max(0, abs(anchorMove) - abs(fingerStep)) : abs(anchorMove)
    offset = minY - fingerY
    following = true
    return .locked(leadExcess: leadExcess)
  }

  /// The pinned anchor changed: lock the new anchor at its next sample (or, before the content started
  /// following, start watching it from there).
  public mutating func repick() {
    offset = nil
    startMinY = nil
  }
}
