import TimelineRows

/// The list's hold decision (`CollectionTimelineController+Hold.swift`), tied to the momentum, not to the frame: growth
/// held once stays held until the momentum ends. The `perFrameHold` mutant restores the earlier per-frame rule (hold
/// only rows within `growthHoldMargin` of the screen, release as soon as a row leaves that band).
///
/// The same latch holds while a refresh's band closes (`beginClosing()`): one ended at the list's top takes the list back
/// to the content's top, either by UIKit's scroll animation, which sets every frame's offset
/// from where it started, over any compensation a batch made meanwhile, or by the bounce of a pull still running. What
/// applied in between would move the post being read by its height, so everything waits until that return is over and
/// no finger is on the list. The closing also ends once the list has rested for `closingSettlePolls` polls (no finger,
/// no deceleration, its offset unchanged), whatever the end of the return was reported as: no missing end (the app
/// sent to the background or the list taken out of its window during the return) can leave the list held.
///
/// A finger that pulls the list down past its top, or past the band of a refresh that runs, begins the same: what came in
/// above would close the space under the finger. It ends in the same way, when the finger is off the list and the bounce
/// is over.
public struct MomentumLatch: Sendable, Equatable {
  /// Per-frame release instead of the latch (the `perFrameHold` probe sensitivity mutant).
  public let perFrame: Bool
  /// A momentum is in progress: it began when the list was seen decelerating with no finger on it.
  public private(set) var isActive = false
  /// A refresh ended at the list's top, or a pull began there, and the return has not been seen over since.
  public private(set) var isClosing = false
  /// Rows whose growth was held in this hold.
  private(set) var heldRows: Set<TimelineRowID> = []
  /// Polls in a row the closing band has rested so far, and the offset of the last poll.
  private var closingRest = 0
  private var closingOffset: Double?

  /// How many polls in a row a list resting during a closing band ends it, without its return's end: half a second at
  /// 60 frames per second. UIKit's return takes about 0.3 s and moves the offset in every frame but its last few (its
  /// curve eases out and its offsets are rounded to the pixel), so a list that rests this long is not returning.
  public static let closingSettlePolls = 30

  public init(perFrame: Bool = false) {
    self.perFrame = perFrame
  }

  /// A momentum or a closing band holds the list's changes.
  public var isHolding: Bool { isActive || isClosing }

  /// A refresh ended with the list at its top, or a finger pulls it down: hold until a poll sees the return over.
  public mutating func beginClosing() {
    isClosing = true
    closingRest = 0
    closingOffset = nil
  }

  /// Polled once per store tick with the scroll view's state. The momentum ends when the list no longer decelerates
  /// (`stopped`) or a touch began (`touch`). A closing band ends when no finger is on the list and either it no longer
  /// returns to its top (`returning`: still above it, or UIKit's return not reported over) or it has rested
  /// (`offset`, the list's offset, unchanged, no deceleration) for `closingSettlePolls` polls (`stopped`). Everything
  /// held is released once neither holds.
  public mutating func poll(
    decelerating: Bool, tracking: Bool, returning: Bool = false, offset: Double = 0
  ) -> GrowthHoldRelease? {
    let wasHolding = isHolding
    var release: GrowthHoldRelease?
    if isActive && (!decelerating || tracking) {
      isActive = false
      release = tracking ? .touch : .stopped
    } else if !isActive && decelerating && !tracking {
      isActive = true
    }
    if isClosing {
      closingRest = !tracking && !decelerating && offset == closingOffset ? closingRest + 1 : 0
      closingOffset = offset
    }
    if isClosing && !tracking && (!returning || closingRest >= Self.closingSettlePolls) {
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
