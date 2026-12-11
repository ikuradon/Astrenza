import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Constants of the finger lock of a real drag (`DeviationEvaluator.judgeFingerLocked`).
  ///
  /// A scroll view starts moving its content only once its pan gesture recognizer began
  /// (`GestureRecord.panBeganFrame`, the independent signal that the gesture reached the list). From that
  /// update on, the content's displacement is one of two finger-derived references, both measured on the
  /// naive control at 0.00 pt (31 real drags and flings on CI):
  /// - the finger's travel since touch-down minus `panHysteresis`, in the direction of travel (23 of 31);
  /// - the finger's travel since the pan began (2 of 31: the pan began late, after a hitch, or the finger
  ///   moved on within the update it began in); in the other 6 both references agree.
  public enum FingerLock {
    /// Finger travel after which a still anchor means the content is not following the finger.
    public static let maximumSlop = 40.0
    /// Travel the scroll view's pan swallows before the content moves, points.
    public static let panHysteresis = 10.0
    /// Anchor movement below this counts as still (positions are pixel aligned).
    static let stillTolerance = 0.01

    /// A still anchor means the content does not follow: the finger travelled `maximumSlop` or more before
    /// the pan began (or without a pan). From the pan's frame on, a still anchor is judged against the
    /// references instead (the travel since the pan began is 0 in that frame; measured: a pan that began
    /// after a 100 ms gap at 41 pt of travel, the content following from the next frame).
    static func notFollowing(finger: Double, touchDown: Double?, frame: Int, panFrame: Int?) -> Bool {
      guard let touchDown, abs(finger - touchDown) >= maximumSlop else { return false }
      return panFrame.map { frame < $0 } ?? true
    }

    /// The expected content displacements once the pan has begun (see the type's documentation).
    public static func expectedDisplacements(finger: Double, touchDown: Double, panBegan: Double) -> [Double] {
      [followedDisplacement(travel: finger - touchDown), finger - panBegan]
    }

    /// Expected content displacement for `travel` (finger y minus touch-down y) once the pan has begun.
    public static func followedDisplacement(travel: Double) -> Double {
      guard abs(travel) > panHysteresis else { return 0 }
      return travel - (travel > 0 ? panHysteresis : -panHysteresis)
    }
  }
#endif
