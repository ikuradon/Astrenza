import TimelineRows

/// The list's momentum hold decision (`CollectionTimelineController+Hold.swift`), tied to the momentum, not to the
/// frame: growth held once stays held until the momentum ends. The `perFrameHold` mutant restores the earlier per-frame rule (hold only rows within
/// `growthHoldMargin` of the screen, release as soon as a row leaves that band).
public struct MomentumLatch: Sendable, Equatable {
  /// Per-frame release instead of the latch (the `perFrameHold` probe sensitivity mutant).
  public let perFrame: Bool
  /// A momentum is in progress: it began when the list was seen decelerating with no finger on it.
  public private(set) var isActive = false
  /// Rows whose growth was held in this momentum.
  private(set) var heldRows: Set<TimelineRowID> = []

  public init(perFrame: Bool = false) {
    self.perFrame = perFrame
  }

  /// Polled once per store tick with the scroll view's state. The momentum ends when the list no longer
  /// decelerates (`stopped`) or a touch began (`touch`); everything held is then released.
  public mutating func poll(decelerating: Bool, tracking: Bool) -> GrowthHoldRelease? {
    if isActive && (!decelerating || tracking) {
      isActive = false
      heldRows.removeAll()
      return tracking ? .touch : .stopped
    }
    if !isActive && decelerating && !tracking { isActive = true }
    return nil
  }

  /// Whether growth of `id` waits: during a momentum every row's growth is held and latched until the
  /// momentum ends. The mutant decides per frame from `inBand` (evaluated only for the mutant).
  public mutating func holds(_ id: TimelineRowID, inBand: () -> Bool) -> Bool {
    guard isActive else { return false }
    if perFrame { return inBand() }
    heldRows.insert(id)
    return true
  }

  /// Whether a top insert or gap load waits: during a momentum, always (the per-frame mutant too).
  public var holdsStructure: Bool { isActive }
}
