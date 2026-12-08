import Testing

@testable import TimelineSpikeKit

/// The fling's hold exercise (one growth of a visible row during the deceleration) and its insert exercise (one
/// top insert during the deceleration) are drawn from their own derived generators: every other draw of the
/// scenario, and so the scenario a seed runs, is unchanged, and so is the hold exercise.
struct ScenarioHoldExerciseTests {
  /// FNV-1a over a canonical description of everything the scenario drew before the hold exercise existed
  /// (start row, and per step its action, phase, duration, placement and injected growth).
  static func fingerprint(_ scenario: SpikeScenario) -> UInt64 {
    var text = "start \(scenario.startRowIndex)\n"
    for step in scenario.steps {
      text += "\(step.index) \(step.phase.rawValue) \(step.action) \(step.duration) \(step.growthPlacement.rawValue) "
      text += step.injectedGrowth.map { "\($0.offset)/\($0.target)/\($0.points)" }.joined(separator: ",") + "\n"
    }
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01B3
    }
    return hash
  }

  /// Recorded with the scenario code before the hold exercise was added (seeds 1-20, time scale 1 and 0.5).
  static let recorded: [Double: [UInt64]] = [
    1.0: [
      0x4DE6_9F8C_1E13_4ECC, 0x8967_FBE8_ACF7_9CB0, 0x45E2_7C9D_240E_280D, 0x5099_A75F_8A8C_9C15,
      0xAED1_BDF7_DB0D_1BB5, 0xF9F7_5DA0_AE7B_A65A, 0x633F_29D7_6C06_4B3A, 0xCC5D_4EA0_2A6B_CDE3,
      0x21F8_2C16_BFCF_50BF, 0x2873_9109_FB88_326E, 0x6C06_B589_CC81_1B0A, 0x0F06_7E23_6BBC_100E,
      0x3FDD_C413_C2C4_2A3B, 0x9C94_E95A_DE9E_56C5, 0x3F5D_2966_BCEA_5EA3, 0x0609_270E_8E74_F75A,
      0xD964_D996_38A5_E993, 0xD5E2_6D99_3D1E_6429, 0x47F4_527F_A8CD_D8D4, 0xA96A_4B87_3085_8DA6,
    ],
    0.5: [
      0xF58B_27AA_381F_DACD, 0x77C4_97BD_7E19_FC31, 0xBE7D_994D_4EA9_73E8, 0x1D54_8F09_CED9_72AF,
      0xA4D4_1357_5E90_CFC2, 0x4E56_460A_39F8_89C9, 0x2D88_38D3_F4EB_1A1A, 0xB4B0_0584_1FD8_DF24,
      0xBB79_A956_9063_5B8A, 0xFA94_4FE3_DD99_E6CF, 0x619B_A3F3_CA8B_E7B8, 0x65CA_E4ED_0D7C_35EB,
      0x1F69_69D2_644E_7D39, 0x15F8_8C66_5112_3779, 0xA52C_0CAA_7F02_A5A8, 0x51FD_C465_9118_519B,
      0x38A3_0622_5B24_5F9B, 0x12B2_EC0B_7A17_3912, 0xE824_A084_C90D_87FE, 0xE20E_4DC0_ABD4_3FB6,
    ],
  ]

  @Test func otherDrawsAreUnchanged() {
    for (timeScale, fingerprints) in Self.recorded {
      for (offset, expected) in fingerprints.enumerated() {
        let seed = UInt64(offset + 1)
        let scenario = SpikeScenario(seed: seed, timeScale: timeScale)
        #expect(Self.fingerprint(scenario) == expected, "seed \(seed) time scale \(timeScale)")
      }
    }
  }

  @Test func everyFullFlingHasOneHoldExerciseOfAVisibleRow() {
    for seed in UInt64(1)...20 {
      for timeScale in [1.0, 0.5] {
        let scenario = SpikeScenario(seed: seed, timeScale: timeScale)
        for step in scenario.steps {
          guard step.phase == .fling else {
            #expect(step.holdExercise == nil, "seed \(seed) step \(step.index)")
            continue
          }
          guard let exercise = step.holdExercise else {
            Issue.record("seed \(seed): the fling has no hold exercise")
            continue
          }
          guard case .visibleBelowTopAnchor = exercise.target else {
            Issue.record("seed \(seed): the hold exercise is not a visible row")
            continue
          }
          // During the deceleration: after the fling growth gate opens (0.25 s after the lift), early
          // enough that most of the momentum is still ahead.
          #expect(exercise.offset >= 0.3 * timeScale && exercise.offset <= 0.45 * timeScale, "seed \(seed)")
          #expect(ResolveScheduleBuilder.growthRange.contains(Int(exercise.points)), "seed \(seed)")
        }
      }
    }
    #expect(SpikeScenario(seed: 3, kind: .staticOnly).steps.allSatisfy { $0.holdExercise == nil })
  }

  /// The hold exercise of every seed is the one drawn before the insert exercise existed (seeds 1-20, time
  /// scale 1): offset in microseconds, points.
  static let recordedHoldExercises: [(offsetMicros: Int, points: Double)] = [
    (347_607, 90), (419_645, 228), (403_241, 209), (387_464, 29), (420_332, 186), (372_203, 131), (402_982, 264),
    (308_605, 88), (378_167, 239), (386_395, 230), (408_889, 194), (342_084, 139), (353_355, 20), (357_867, 113),
    (368_972, 189), (401_448, 58), (306_179, 155), (415_331, 35), (331_119, 266), (437_341, 150),
  ]

  @Test func holdExerciseIsUnchangedByTheInsertExercise() {
    for (offset, expected) in Self.recordedHoldExercises.enumerated() {
      let seed = UInt64(offset + 1)
      let exercise = SpikeScenario(seed: seed).steps.first { $0.phase == .fling }?.holdExercise
      #expect(exercise.map { Int(($0.offset * 1e6).rounded()) } == expected.offsetMicros, "seed \(seed)")
      #expect(exercise?.points == expected.points, "seed \(seed)")
    }
  }

  @Test func everyFullFlingHasOneInsertExerciseDuringTheDeceleration() {
    for seed in UInt64(1)...20 {
      for timeScale in [1.0, 0.5] {
        for step in SpikeScenario(seed: seed, timeScale: timeScale).steps {
          guard step.phase == .fling else {
            #expect(step.insertExercise == nil, "seed \(seed) step \(step.index)")
            continue
          }
          guard let insert = step.insertExercise else {
            Issue.record("seed \(seed): the fling has no insert exercise")
            continue
          }
          #expect(insert.offset >= 0.3 * timeScale && insert.offset <= 0.5 * timeScale, "seed \(seed)")
          #expect((1...5).contains(insert.count), "seed \(seed)")
        }
      }
    }
    #expect(SpikeScenario(seed: 3, kind: .staticOnly).steps.allSatisfy { $0.insertExercise == nil })
    let counts = (UInt64(1)...20).compactMap {
      SpikeScenario(seed: $0).steps.first { $0.phase == .fling }?.insertExercise
    }
    #expect(Set(counts.map(\.count)).count > 1, "the insert exercise does not depend on the seed")
  }

  @Test func holdExerciseDependsOnTheSeed() {
    let exercises = (UInt64(1)...20).compactMap {
      SpikeScenario(seed: $0).steps.first { $0.phase == .fling }?.holdExercise
    }
    #expect(exercises.count == 20)
    #expect(Set(exercises.map(\.points)).count > 1)
  }
}
