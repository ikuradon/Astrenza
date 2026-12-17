import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// When a real drag or fling is tried again. One rule for the synthetic gate, the fault-matrix controls and the
  /// home replay; the strict checker (`scripts/spike-report.py`) checks the attempts of a report against it.
  ///
  /// - A passed or failed attempt is final: a failure is never repeated.
  /// - An inconclusive attempt is repeated while fewer than `counted` attempts that count have been made. A
  ///   touch-gap attempt (inconclusive with `ProbeFailureReason.touchGapBeforeLift` among its reasons, whatever
  ///   else it lists) does not count: the touches, not the list, made it unjudgeable, and it is never a pass.
  /// - With hitch retries (`-TimelineHitchRetries N`, CI), an attempt that is inconclusive only because of a
  ///   hitch or stall window is repeated while fewer than `counted + N` attempts that count have been made.
  /// - Never more than `maximum` attempts in all.
  public enum InteractionAttempts {
    /// Attempts that count: every attempt but the touch-gap ones.
    public static let counted = 3
    /// Attempts in all, touch-gap ones included.
    public static let maximum = 6

    public enum Outcome: Hashable, Sendable {
      case passed
      case failed
      /// `touchGap`: `touchGapBeforeLift` is among the reasons. `hitchWindowOnly`: every reason is a hitch or
      /// stall window's (`ProbeFailureReason.isHitchWindowInconclusive`).
      case inconclusive(touchGap: Bool, hitchWindowOnly: Bool)

      /// Whether the attempt counts toward `counted`: every attempt but a touch-gap one.
      public var countsAsAttempt: Bool {
        if case .inconclusive(touchGap: true, _) = self { false } else { true }
      }
    }

    /// Whether another attempt follows `outcomes`, every attempt made so far in order (the last one just made).
    /// `hitchRetries` is clamped to 0...`maximum - counted`.
    public static func repeats(after outcomes: [Outcome], hitchRetries: Int = 0) -> Bool {
      guard case .inconclusive(let touchGap, let hitchWindowOnly) = outcomes.last, outcomes.count < maximum
      else { return false }
      if touchGap { return true }
      let made = outcomes.filter(\.countsAsAttempt).count
      let extra = min(max(hitchRetries, 0), maximum - counted)
      return made < counted || (hitchWindowOnly && made < counted + extra)
    }
  }
#endif
