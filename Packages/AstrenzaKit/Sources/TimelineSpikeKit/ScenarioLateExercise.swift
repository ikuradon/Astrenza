// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// A late insert or removal of the R11 exercise (decision 0002): rows arriving in the middle of the list, or a
  /// row going away, after the list showed it. `target` resolves against the top anchor when it fires; an insert
  /// goes directly below the target row, a removal removes it.
  public struct LateChange: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
      /// `count` rows inserted below the target row.
      case insert(count: Int)
      /// The target row removed.
      case removal
    }

    /// Seconds after the step starts (already scaled).
    public let offset: Double
    public let kind: Kind
    /// Far above or below the screen (`aboveTopAnchor`, `belowTopAnchor`): it applies at once. A visible row
    /// below the top anchor (`visibleBelowTopAnchor`): its position is on screen and it waits.
    public let target: RelativeRowTarget

    public init(offset: Double, kind: Kind, target: RelativeRowTarget) {
      self.offset = offset
      self.kind = kind
      self.target = target
    }

    /// The change's position is on screen when it arrives: under rule R11 it waits.
    public var isOnScreen: Bool {
      if case .visibleBelowTopAnchor = target { return true }
      return false
    }
  }

  extension SpikeScenario {
    /// Salt of the late exercise's generator.
    static let lateExerciseSalt: UInt64 = 0x1A7E

    /// The last resolves step's late exercise (rule R11), in this order: an insert of 1 to 4 rows 12 to 16 rows
    /// above the top anchor and a removal 30 to 40 rows below it (both far off screen, 0.2 to 0.6 s into the
    /// step), then an insert of 1 to 3 rows below the first or second visible row below the top anchor and a
    /// removal of the third or fourth (on screen, 0.3 to 0.8 s into the step).
    static func lateExercise(timeScale: Double, using generator: inout SeededGenerator) -> [LateChange] {
      func offset(_ range: ClosedRange<Double>) -> Double { generator.double(in: range) * timeScale }
      return [
        LateChange(
          offset: offset(0.2...0.6), kind: .insert(count: generator.int(in: 1...4)),
          target: .aboveTopAnchor(rows: generator.int(in: 12...16))),
        LateChange(
          offset: offset(0.2...0.6), kind: .removal, target: .belowTopAnchor(rows: generator.int(in: 30...40))),
        LateChange(
          offset: offset(0.3...0.8), kind: .insert(count: generator.int(in: 1...3)),
          target: .visibleBelowTopAnchor(rank: generator.int(in: 0...1))),
        LateChange(
          offset: offset(0.3...0.8), kind: .removal, target: .visibleBelowTopAnchor(rank: generator.int(in: 2...3))),
      ]
    }
  }
#endif
