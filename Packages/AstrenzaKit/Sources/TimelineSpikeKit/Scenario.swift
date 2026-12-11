// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// What the probe measures in a phase. Binding deviation formulas per kind are in `DeviationEvaluator`.
  public enum ProbePhaseKind: String, CaseIterable, Hashable, Sendable, Codable {
    /// Nothing scripted; only rows the phase allows may grow.
    case idle
    /// Resolves running (policy-compliant and allowed growth).
    case resolves
    /// Events inserted above the anchor (at-top policy: keep the anchor, show an "N new" pill).
    case topInserts
    /// A gap row in the middle loads and inserts events in place.
    case gapLoad
    /// A user-started expand of a row below the top anchor. Only the top anchor is held.
    case expandBelowAnchor
    /// The user mutes the author of a visible row: rows dim in place, heights unchanged.
    case mute
    /// Dynamic Type size change while scrolled into the middle.
    case dynamicType
    /// The harness moves the scroll view by known deltas each display-link tick.
    case scriptedScroll
    /// A real XCUITest drag, with growth above the anchor.
    case drag
    /// A real fling; growth above the anchor during deceleration.
    case fling
    /// Relaunch restore of the saved anchor.
    case relaunchRestore

    /// Phases in which the anchor must not move at all (`|y - y0|`).
    public var isStatic: Bool {
      switch self {
      case .idle, .resolves, .topInserts, .gapLoad, .expandBelowAnchor, .mute, .dynamicType: true
      case .scriptedScroll, .drag, .fling, .relaunchRestore: false
      }
    }

    /// Phases in which the probe may re-pick the anchor when its predicted position leaves the viewport.
    public var allowsRepick: Bool {
      self == .scriptedScroll || self == .drag || self == .fling
    }
  }

  /// Where unclamped growth may happen in a phase, relative to the pinned anchors. The harness holds
  /// growth that is not allowed yet (see `ResolveCoalescer.tick(now:isAllowed:)`); the scenario tag
  /// decides whether the secondary anchor is checked.
  public enum GrowthPlacement: String, Hashable, Sendable, Codable {
    /// No unclamped growth in this phase.
    case none
    /// Only rows strictly above the top anchor may grow. Both anchors are held.
    case aboveAnchors
    /// Only rows below the top anchor may grow (inside the viewport included). Only the top anchor is held.
    case belowTopAnchor

    /// Whether growth on the row at `rowIndex` is allowed while the top anchor is at `topAnchorIndex`.
    public func allowsGrowth(rowIndex: Int, topAnchorIndex: Int) -> Bool {
      switch self {
      case .none: false
      case .aboveAnchors: rowIndex < topAnchorIndex
      case .belowTopAnchor: rowIndex > topAnchorIndex
      }
    }

    /// The secondary mid-viewport anchor is checked only when all height changes are above both anchors.
    public var checksSecondaryAnchor: Bool {
      self == .aboveAnchors || self == .none
    }
  }

  /// A row chosen relative to the pinned top anchor at run time.
  public enum RelativeRowTarget: Hashable, Sendable, Codable {
    /// The row `rows` positions above the top anchor (1 = directly above).
    case aboveTopAnchor(rows: Int)
    /// The row `rows` positions below the top anchor (1 = directly below).
    case belowTopAnchor(rows: Int)
    /// The top anchor row itself.
    case topAnchor
    /// A row below the top anchor whose top is inside the viewport: the `rank`-th such row in store order
    /// (wrapping around the rows available). Resolved by the harness from the probe's geometry.
    case visibleBelowTopAnchor(rank: Int)

    /// Index of the target given the top anchor index, or `nil` when it falls outside the rows or needs
    /// geometry (`visibleBelowTopAnchor`).
    public func resolve(topAnchorIndex: Int, rowCount: Int) -> Int? {
      let index: Int
      switch self {
      case .aboveTopAnchor(let rows): index = topAnchorIndex - rows
      case .belowTopAnchor(let rows): index = topAnchorIndex + rows
      case .topAnchor: index = topAnchorIndex
      case .visibleBelowTopAnchor: return nil
      }
      return (0..<rowCount).contains(index) ? index : nil
    }
  }

  /// Unclamped growth injected at a fixed time inside a step, independent of the per-event schedule.
  public struct GrowthInjection: Hashable, Sendable {
    /// Seconds after the step starts (already scaled by `timeScale`).
    public let offset: Double
    public let target: RelativeRowTarget
    public let points: Double

    public init(offset: Double, target: RelativeRowTarget, points: Double) {
      self.offset = offset
      self.target = target
      self.points = points
    }
  }

  /// A top insert inside a `topInserts` step.
  public struct TopInsert: Hashable, Sendable {
    /// Seconds after the step starts (already scaled).
    public let offset: Double
    /// 1 to 5 events.
    public let count: Int

    public init(offset: Double, count: Int) {
      self.offset = offset
      self.count = count
    }
  }

  /// Dynamic Type sizes the scenario switches between. Mirrors SwiftUI `DynamicTypeSize` without the import.
  public enum SpikeDynamicTypeSize: String, CaseIterable, Hashable, Sendable, Codable {
    case large
    case xLarge
    case xxLarge
    case xxxLarge
    case accessibility2
  }

  /// What a step does.
  public enum ScenarioAction: Hashable, Sendable {
    /// Wait for `duration` while resolves run.
    case hold
    /// Insert events at the top at the given times.
    case topInserts([TopInsert])
    /// Load the gap row in the middle, inserting `count` events in place of it.
    case gapLoad(count: Int)
    /// User-started "show more" / content reveal on a row below the top anchor.
    case expand(RelativeRowTarget)
    /// The harness scrolls the found `UIScrollView` by `deltas[i]` points on display-link tick `i`
    /// (positive = content moves up, the user reads further down). Not during deceleration.
    case scriptedScroll(deltas: [Double])
    /// Real drag: the finger moves by `distance` points (negative = up) over `duration` seconds.
    case drag(distance: Double, duration: Double)
    /// Real fling: a fast swipe of `distance` points; the phase lasts until deceleration stops.
    case fling(distance: Double)
    /// Change Dynamic Type to `size` while scrolled into the middle.
    case dynamicType(SpikeDynamicTypeSize)
    /// The user mutes the author of the target row (owner decision: dim in place, same height).
    case muteAuthor(RelativeRowTarget)
    /// Save the anchor, terminate and relaunch, then measure the restore.
    case relaunchCheckpoint
  }

  /// One step of a scenario: an action, the probe phase that measures it, and its growth rules.
  public struct ScenarioStep: Hashable, Sendable {
    public let index: Int
    public let action: ScenarioAction
    public let phase: ProbePhaseKind
    /// Seconds (already scaled). For drag and fling the minimum; the phase ends when motion stops.
    public let duration: Double
    /// Which rows may grow (per-event growth resolves and injections).
    public let growthPlacement: GrowthPlacement
    /// Growth placed by the script, so that drags and flings always see growth above the anchor. Offsets
    /// are from the phase start; for a fling, from the lift (growth during the deceleration).
    public let injectedGrowth: [GrowthInjection]
    /// Full fling only: one growth of a visible row during the deceleration (offset from the lift), which a
    /// list with a momentum hold (plan 4.5 c) holds until the momentum ends. The phase requires that it was
    /// held and released within the phase, so every seed exercises the hold. Drawn from its own derived
    /// generator: the other draws of the scenario do not depend on it.
    public let holdExercise: GrowthInjection?
    /// Full fling only: one top insert during the deceleration (offset from the lift), which the momentum hold
    /// holds until the momentum ends like growth (decision 0002 "Hold"). The phase requires that it was held and
    /// released, applied with compensation, within the phase. Drawn from its own derived generator, like
    /// `holdExercise`. (A gap load is not exercised in the fling: the scenario has one gap, which the later
    /// `gapLoad` step loads.)
    public let insertExercise: TopInsert?
    /// The last resolves step only: late inserts and removals (rule R11), one of each far off screen, which apply
    /// at once, and one of each at a visible row, which wait to the end of the phase. Drawn from its own derived
    /// generator, like `holdExercise`.
    public let lateExercise: [LateChange]

    public init(
      index: Int, action: ScenarioAction, phase: ProbePhaseKind, duration: Double, growthPlacement: GrowthPlacement,
      injectedGrowth: [GrowthInjection] = [], holdExercise: GrowthInjection? = nil, insertExercise: TopInsert? = nil,
      lateExercise: [LateChange] = []
    ) {
      self.index = index
      self.action = action
      self.phase = phase
      self.duration = duration
      self.growthPlacement = growthPlacement
      self.injectedGrowth = injectedGrowth
      self.holdExercise = holdExercise
      self.insertExercise = insertExercise
      self.lateExercise = lateExercise
    }

    /// Whether the probe also holds a secondary mid-viewport anchor in this step.
    public var checksSecondaryAnchor: Bool {
      growthPlacement.checksSecondaryAnchor && phase != .expandBelowAnchor && !phase.allowsRepick
        && phase != .dynamicType && phase != .relaunchRestore
    }
  }

  /// What to do when new posts arrive while the user is at the very top.
  public enum AtTopPolicy: String, Hashable, Sendable, Codable {
    /// Owner decision: keep the anchor and show an "N new" pill. Measured like any other insert.
    case keepAnchorShowPill
    /// Show the newest posts (scroll to top). Not measured by the anchor probe.
    case showNewest
  }

  /// Kinds of scenario.
  public enum ScenarioKind: String, Hashable, Sendable, Codable {
    /// Every step type, with resolves, growth and inserts.
    case full
    /// No resolves, no growth, no inserts: real drags and flings for calibration (no false positives)
    /// and probe fault injection.
    case staticOnly
  }

  /// A deterministic scenario script for a seed.
  public struct SpikeScenario: Hashable, Sendable {
    public let seed: UInt64
    public let kind: ScenarioKind
    /// Multiplies every delay and duration (CI compresses with values below 1).
    public let timeScale: Double
    public let atTopPolicy: AtTopPolicy
    /// Row index the harness scrolls to before the first step ("scrolled into the middle").
    public let startRowIndex: Int
    public let steps: [ScenarioStep]

    public init(
      seed: UInt64, kind: ScenarioKind = .full, timeScale: Double = 1.0, atTopPolicy: AtTopPolicy = .keepAnchorShowPill,
      eventCount: Int = SyntheticTimeline.defaultEventCount
    ) {
      precondition(timeScale > 0, "timeScale must be positive (seed \(seed))")
      self.seed = seed
      self.kind = kind
      self.timeScale = timeScale
      self.atTopPolicy = atTopPolicy
      var generator = SeededGenerator(seed: seed).fork(0x5CE)
      // Somewhere in the upper half, so the gap (at the middle) is below and enough rows are above.
      self.startRowIndex = generator.int(in: max(1, eventCount / 8)...max(1, eventCount / 3))
      switch kind {
      case .full:
        // Separate streams for the hold, insert and late exercises, so every other step draws exactly as before
        // they existed, and the hold exercise as before the insert exercise.
        var exerciseGenerator = SeededGenerator(seed: seed).fork(Self.holdExerciseSalt)
        var insertGenerator = SeededGenerator(seed: seed).fork(Self.insertExerciseSalt)
        var lateGenerator = SeededGenerator(seed: seed).fork(Self.lateExerciseSalt)
        self.steps = Self.fullSteps(
          timeScale: timeScale, using: &generator,
          exercises: Exercises(
            hold: Self.holdExercise(timeScale: timeScale, using: &exerciseGenerator),
            insert: Self.insertExercise(timeScale: timeScale, using: &insertGenerator),
            late: Self.lateExercise(timeScale: timeScale, using: &lateGenerator)))
      case .staticOnly: self.steps = Self.staticSteps(timeScale: timeScale, using: &generator)
      }
    }

    private static func staticSteps(timeScale: Double, using generator: inout SeededGenerator) -> [ScenarioStep] {
      var builder = StepBuilder(timeScale: timeScale)
      builder.add(.hold, .idle, seconds: 2, growth: .none)
      builder.add(.drag(distance: -generator.double(in: 150...300), duration: 1.0), .drag, seconds: 1, growth: .none)
      builder.add(.hold, .idle, seconds: 1, growth: .none)
      builder.add(.drag(distance: generator.double(in: 150...300), duration: 1.0), .drag, seconds: 1, growth: .none)
      builder.add(.hold, .idle, seconds: 2, growth: .none)
      // Flings without growth: the deceleration model must hold on its own (no false positives).
      builder.add(.fling(distance: -generator.double(in: 300...500)), .fling, seconds: 1.5, growth: .none)
      builder.add(.hold, .idle, seconds: 1, growth: .none)
      builder.add(.fling(distance: generator.double(in: 300...500)), .fling, seconds: 1.5, growth: .none)
      builder.add(.hold, .idle, seconds: 1, growth: .none)
      return builder.steps
    }

    /// Top inserts over about 4 s: offsets (scaled) and the unscaled span.
    private static func topInserts(
      timeScale: Double, using generator: inout SeededGenerator
    ) -> (inserts: [TopInsert], seconds: Double) {
      var inserts: [TopInsert] = []
      var offset = 0.0
      while offset < 4 {
        offset += generator.double(in: 0.2...1.2)
        inserts.append(TopInsert(offset: offset * timeScale, count: generator.int(in: 1...5)))
      }
      return (inserts, offset)
    }

    /// Salt of the hold exercise's generator (`SeededGenerator.fork(_:)` of the seed).
    static let holdExerciseSalt: UInt64 = 0x401D

    /// The fling's hold exercise: the first visible row below the top anchor (the one that leaves the top of
    /// the viewport first while the content moves up) grows 0.3 to 0.45 s after the lift, once the fling's
    /// growth gate is open (0.25 s after the lift) and most of the momentum is still ahead.
    private static func holdExercise(timeScale: Double, using generator: inout SeededGenerator) -> GrowthInjection {
      GrowthInjection(
        offset: generator.double(in: 0.3...0.45) * timeScale, target: .visibleBelowTopAnchor(rank: 0),
        points: Double(generator.int(in: ResolveScheduleBuilder.growthRange)))
    }

    /// Salt of the insert exercise's generator.
    static let insertExerciseSalt: UInt64 = 0x1A5E

    /// The fling's insert exercise: 1 to 5 events inserted at the top 0.3 to 0.5 s after the lift, once the
    /// fling's growth gate is open and most of the momentum is still ahead.
    private static func insertExercise(timeScale: Double, using generator: inout SeededGenerator) -> TopInsert {
      TopInsert(offset: generator.double(in: 0.3...0.5) * timeScale, count: generator.int(in: 1...5))
    }

    /// The exercises drawn from their own generators.
    private struct Exercises {
      let hold: GrowthInjection
      let insert: TopInsert
      let late: [LateChange]
    }

    private static func fullSteps(
      timeScale: Double, using generator: inout SeededGenerator, exercises: Exercises
    ) -> [ScenarioStep] {
      var builder = StepBuilder(timeScale: timeScale)
      func growthAbove(_ count: Int, within seconds: Double, from start: Double = 0) -> [GrowthInjection] {
        (0..<count).map { _ in
          GrowthInjection(
            offset: generator.double(in: start...seconds) * timeScale,
            target: .aboveTopAnchor(rows: generator.int(in: 1...6)),
            points: Double(generator.int(in: ResolveScheduleBuilder.growthRange)))
        }
      }

      func growthInside(_ count: Int, within seconds: Double) -> [GrowthInjection] {
        (0..<count).map { _ in
          GrowthInjection(
            offset: generator.double(in: 0.2...seconds) * timeScale,
            target: .visibleBelowTopAnchor(rank: generator.int(in: 0...3)),
            points: Double(generator.int(in: ResolveScheduleBuilder.growthRange)))
        }
      }

      builder.add(.hold, .idle, seconds: 1, growth: .none)
      builder.add(.hold, .resolves, seconds: 3, growth: .aboveAnchors, inject: growthAbove(3, within: 3))
      // Growth inside the viewport, below the top anchor: only the top anchor is held.
      builder.add(.hold, .resolves, seconds: 2, growth: .belowTopAnchor, inject: growthInside(2, within: 1.5))

      let (inserts, insertSeconds) = topInserts(timeScale: timeScale, using: &generator)
      builder.add(.topInserts(inserts), .topInserts, seconds: insertSeconds + 0.5, growth: .aboveAnchors)

      builder.add(
        .expand(.belowTopAnchor(rows: generator.int(in: 1...2))), .expandBelowAnchor, seconds: 1, growth: .none)

      let ticks = Int(60 * 2 * timeScale.squareRoot()) + 30
      let speed = generator.double(in: 4...12)
      // Smooth ease-in / ease-out profile, peak `speed` points per tick.
      let deltas = (0..<ticks).map { index -> Double in
        let progress = (Double(index) + 0.5) / Double(ticks)
        return speed * 4 * progress * (1 - progress)
      }
      builder.add(
        .scriptedScroll(deltas: deltas), .scriptedScroll, seconds: Double(ticks) / 60, growth: .aboveAnchors,
        inject: growthAbove(3, within: Double(ticks) / 60))

      builder.add(
        .drag(distance: -generator.double(in: 200...400), duration: 1.5), .drag, seconds: 1.5, growth: .aboveAnchors,
        inject: growthAbove(3, within: 1.5))
      // Fling growth lands during the deceleration (offsets from the lift), after the onset and before the
      // stopping range, where every presented sample can be judged against the trajectory.
      builder.add(
        .fling(distance: -generator.double(in: 300...500)), .fling, seconds: 1.5, growth: .aboveAnchors,
        inject: growthAbove(4, within: 0.65, from: 0.3), holdExercise: exercises.hold,
        insertExercise: exercises.insert)

      builder.add(.gapLoad(count: generator.int(in: 20...60)), .gapLoad, seconds: 1.5, growth: .aboveAnchors)
      builder.add(
        .dynamicType(generator.pick([.xLarge, .xxLarge, .xxxLarge])), .dynamicType, seconds: 1.5, growth: .none)
      builder.add(.dynamicType(.large), .dynamicType, seconds: 1.5, growth: .none)
      builder.add(.muteAuthor(.belowTopAnchor(rows: generator.int(in: 0...2))), .mute, seconds: 1, growth: .none)
      builder.add(
        .hold, .resolves, seconds: 2, growth: .aboveAnchors, inject: growthAbove(2, within: 2), late: exercises.late)
      builder.add(.relaunchCheckpoint, .relaunchRestore, seconds: 2, growth: .none)
      return builder.steps
    }
  }

  private struct StepBuilder {
    let timeScale: Double
    var steps: [ScenarioStep] = []

    mutating func add(
      _ action: ScenarioAction, _ phase: ProbePhaseKind, seconds: Double, growth: GrowthPlacement,
      inject: [GrowthInjection] = [], holdExercise: GrowthInjection? = nil, insertExercise: TopInsert? = nil,
      late: [LateChange] = []
    ) {
      steps.append(
        ScenarioStep(
          index: steps.count, action: action, phase: phase, duration: seconds * timeScale, growthPlacement: growth,
          injectedGrowth: inject, holdExercise: holdExercise, insertExercise: insertExercise, lateExercise: late))
    }
  }
#endif
