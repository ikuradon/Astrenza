import Foundation
import TimelineSpikeKit

/// Launch configuration of the row-stability spike, read from launch arguments, for example
/// `-TimelineSpike YES -TimelineImplementation collection -TimelineSeeds 1-20 -TimelineTimeScale 0.5`.
///
/// | Argument | Meaning |
/// | --- | --- |
/// | `-TimelineSpike YES` | Show the spike harness instead of the normal app |
/// | `-TimelineImplementation naive\|collection\|swiftUI\|swiftUIList` | List implementation (default `naive`) |
/// | `-TimelineSeeds 1-20` or `1,4,7` (or `-TimelineSeed N`) | Seeds run one after another in this launch |
/// | `-TimelineScenario full\|staticOnly` | Scenario kind (default `full`) |
/// | `-TimelineTimeScale x` | Multiplies every delay and duration (default 1) |
/// | `-TimelineInteractive YES` | XCUITest performs real drags and flings; otherwise they are skipped |
/// | `-TimelinePhases idle,relaunchRestore` | Run only steps of these phase kinds |
/// | `-TimelineRestore YES` | Measure the relaunch restore of the saved checkpoints |
/// | `-TimelineFault transient:2\|permanent:1.5[@idle\|@fling]` | Shift the list content in the first idle phase or mid-fling |
/// | `-TimelineSoak YES` | Smoothness soak: resolves, inserts and gap loads while a test scrolls |
/// | `-TimelineReportName name` | Report file name in Documents (default `timeline-probe`) |
/// | `-TimelineDumpSamples YES` | Include raw samples in the report file |
/// | `-TimelineReportCopyDirectory dir` | Simulator only: also write the report into this directory |
struct TimelineSpikeConfiguration: Equatable {
  var implementation: TimelineImplementation
  var seeds: [UInt64]
  var timeScale: Double
  var scenario: ScenarioKind
  var interactive = false
  var phases: Set<ProbePhaseKind>?
  var restore = false
  var fault: SpikeFault?
  var soak = false
  var reportName = "timeline-probe"
  var dumpSamples = false
  /// Further attempts of an interaction that is inconclusive only because of a hitch or stall window
  /// (`-TimelineHitchRetries`, CI; at most `TimelineSpikeHarness.maximumHitchRetries`).
  var hitchRetries = 0
  /// Simulator only (UI tests on CI): a second directory for the report file, because the app's data
  /// container is not guaranteed to survive the test run.
  var reportCopyDirectory: String?

  var seed: UInt64 { seeds.first ?? 1 }

  var mode: String {
    if soak { return "soak" }
    return restore ? "restore" : "scenario"
  }

  /// `nil` unless the app was launched with `-TimelineSpike YES`.
  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> TimelineSpikeConfiguration? {
    guard defaults.bool(forKey: "TimelineSpike") else { return nil }
    let implementation =
      defaults.string(forKey: "TimelineImplementation").flatMap(TimelineImplementation.init(rawValue:)) ?? .naive
    let seeds =
      defaults.string(forKey: "TimelineSeeds").flatMap(parseSeeds)
      ?? [defaults.string(forKey: "TimelineSeed").flatMap { UInt64($0) } ?? 1]
    let timeScale =
      defaults.object(forKey: "TimelineTimeScale") == nil ? 1 : defaults.double(forKey: "TimelineTimeScale")
    let scenario = defaults.string(forKey: "TimelineScenario").flatMap(ScenarioKind.init(rawValue:)) ?? .full
    var configuration = TimelineSpikeConfiguration(
      implementation: implementation, seeds: seeds.isEmpty ? [1] : seeds, timeScale: timeScale > 0 ? timeScale : 1,
      scenario: scenario)
    configuration.interactive = defaults.bool(forKey: "TimelineInteractive")
    configuration.phases = defaults.string(forKey: "TimelinePhases").map { list in
      Set(list.split(separator: ",").compactMap { ProbePhaseKind(rawValue: String($0)) })
    }
    configuration.restore = defaults.bool(forKey: "TimelineRestore")
    configuration.fault = defaults.string(forKey: "TimelineFault").flatMap(SpikeFault.init(argument:))
    configuration.soak = defaults.bool(forKey: "TimelineSoak")
    configuration.reportName = defaults.string(forKey: "TimelineReportName") ?? configuration.reportName
    configuration.dumpSamples = defaults.bool(forKey: "TimelineDumpSamples")
    configuration.hitchRetries = defaults.integer(forKey: "TimelineHitchRetries")
    #if targetEnvironment(simulator)
      configuration.reportCopyDirectory = defaults.string(forKey: "TimelineReportCopyDirectory")
    #endif
    return configuration
  }

  /// `1-20`, `1,4,7` or a mix (`1-3,9`).
  static func parseSeeds(_ text: String) -> [UInt64]? {
    var seeds: [UInt64] = []
    for part in text.split(separator: ",") {
      let bounds = part.split(separator: "-").compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
      switch bounds.count {
      case 1: seeds.append(bounds[0])
      case 2 where bounds[0] <= bounds[1]: seeds.append(contentsOf: bounds[0]...bounds[1])
      default: return nil
      }
    }
    return seeds.isEmpty ? nil : seeds
  }
}
