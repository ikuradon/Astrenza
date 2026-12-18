import TimelineRows

/// The list's hold decision (`CollectionTimelineController+Hold.swift`), tied to the momentum, not to the frame: growth
/// held once stays held until the momentum ends. The `perFrameHold` mutant restores the earlier per-frame rule (hold
/// only rows within `growthHoldMargin` of the screen, release as soon as a row leaves that band).
///
/// The same latch holds while the refresh control's band closes (`beginClosing()`): a control ended at the list's top
/// makes UIKit animate the offset back to the content's top, and that animation sets every frame's offset from where
/// it started, over any compensation a batch made meanwhile. What applied in between would move the post being read by
/// its height, so everything waits until that return is over and no finger is on the list.
public struct MomentumLatch: Sendable, Equatable {
  /// Per-frame release instead of the latch (the `perFrameHold` probe sensitivity mutant).
  public let perFrame: Bool
  /// A momentum is in progress: it began when the list was seen decelerating with no finger on it.
  public private(set) var isActive = false
  /// The refresh control ended at the list's top, and its band's return has not been seen over since.
  public private(set) var isClosing = false
  /// Rows whose growth was held in this hold.
  private(set) var heldRows: Set<TimelineRowID> = []

  public init(perFrame: Bool = false) {
    self.perFrame = perFrame
  }

  /// A momentum or a closing band holds the list's changes.
  public var isHolding: Bool { isActive || isClosing }

  /// The refresh control ended with the list at its top: hold until a poll sees the band's return over.
  public mutating func beginClosing() {
    isClosing = true
  }

  /// Polled once per store tick with the scroll view's state. The momentum ends when the list no longer decelerates
  /// (`stopped`) or a touch began (`touch`). A closing band ends when the list no longer returns to its top
  /// (`returning`: still above it, or UIKit's animation still running) and no finger is on it (`stopped`). Everything
  /// held is released once neither holds.
  public mutating func poll(decelerating: Bool, tracking: Bool, returning: Bool = false) -> GrowthHoldRelease? {
    let wasHolding = isHolding
    var release: GrowthHoldRelease?
    if isActive && (!decelerating || tracking) {
      isActive = false
      release = tracking ? .touch : .stopped
    } else if !isActive && decelerating && !tracking {
      isActive = true
    }
    if isClosing && !returning && !tracking {
      isClosing = false
      release = release ?? .stopped
    }
    guard wasHolding, !isHolding, let release else { return nil }
    heldRows.removeAll()
    return release
  }

  /// Whether growth of `id` waits: while the latch holds every row's growth is held and latched until it ends. The
  /// mutant decides per frame from `inBand` (evaluated only for the mutant).
  public mutating func holds(_ id: TimelineRowID, inBand: () -> Bool) -> Bool {
    guard isHolding else { return false }
    if perFrame { return inBand() }
    heldRows.insert(id)
    return true
  }

  /// Whether a top insert or gap load waits: during a momentum or a closing band, always (the per-frame mutant too).
  public var holdsStructure: Bool { isHolding }
}
