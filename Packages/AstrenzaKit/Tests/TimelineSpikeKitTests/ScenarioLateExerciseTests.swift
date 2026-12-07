import Testing

@testable import TimelineSpikeKit

/// The late exercise (rule R11): the last resolves step, and only it, carries one far off-screen insert and
/// removal and one on-screen insert and removal, drawn from its own derived generator (the scenario's other
/// draws are pinned by `ScenarioHoldExerciseTests.otherDrawsAreUnchanged`).
struct ScenarioLateExerciseTests {
  @Test func onlyTheLastResolvesStepHasTheLateExercise() {
    for seed in UInt64(1)...20 {
      for timeScale in [1.0, 0.5] {
        let steps = SpikeScenario(seed: seed, timeScale: timeScale).steps
        let last = steps.last { $0.phase == .resolves }
        for step in steps where step.index != last?.index {
          #expect(step.lateExercise.isEmpty, "seed \(seed) step \(step.index)")
        }
        guard let late = last?.lateExercise, late.count == 4 else {
          Issue.record("seed \(seed): the last resolves step has no late exercise of four changes")
          continue
        }
        Self.check(late, seed: seed, timeScale: timeScale, duration: last?.duration ?? 0)
      }
    }
    #expect(SpikeScenario(seed: 3, kind: .staticOnly).steps.allSatisfy { $0.lateExercise.isEmpty })
  }

  @Test func lateExerciseDependsOnTheSeed() {
    let exercises = (UInt64(1)...20).compactMap { SpikeScenario(seed: $0).steps.last { $0.phase == .resolves } }
      .map(\.lateExercise)
    #expect(exercises.count == 20)
    #expect(Set(exercises).count > 1)
  }

  /// Off screen first (an insert far above, a removal far below), then on screen (an insert below the first or
  /// second visible row, a removal of the third or fourth), all inside the step.
  static func check(_ late: [LateChange], seed: UInt64, timeScale: Double, duration: Double) {
    #expect(late.map(\.isOnScreen) == [false, false, true, true], "seed \(seed)")
    if case .insert(let count) = late[0].kind, case .aboveTopAnchor(let rows) = late[0].target {
      #expect((1...4).contains(count) && (12...16).contains(rows), "seed \(seed)")
    } else {
      Issue.record("seed \(seed): the first late change is not an insert far above")
    }
    if case .removal = late[1].kind, case .belowTopAnchor(let rows) = late[1].target {
      #expect((30...40).contains(rows), "seed \(seed)")
    } else {
      Issue.record("seed \(seed): the second late change is not a removal far below")
    }
    if case .insert(let count) = late[2].kind, case .visibleBelowTopAnchor(let rank) = late[2].target {
      #expect((1...3).contains(count) && (0...1).contains(rank), "seed \(seed)")
    } else {
      Issue.record("seed \(seed): the third late change is not an insert below a visible row")
    }
    if case .removal = late[3].kind, case .visibleBelowTopAnchor(let rank) = late[3].target {
      #expect((2...3).contains(rank), "seed \(seed)")
    } else {
      Issue.record("seed \(seed): the fourth late change is not a removal of a visible row")
    }
    for change in late {
      let range = change.isOnScreen ? 0.3...0.8 : 0.2...0.6
      #expect(change.offset >= range.lowerBound * timeScale && change.offset <= range.upperBound * timeScale)
      #expect(change.offset < duration, "seed \(seed): a late change after the step")
    }
  }
}
