import Foundation
import SwiftUI
import TimelineSpikeKit

/// Launch configuration of the row-stability spike, read from launch arguments
/// (for example `-TimelineSpike YES -TimelineImplementation collection -TimelineSeed 7`).
struct TimelineSpikeConfiguration: Equatable {
  var implementation: TimelineImplementation
  var seed: UInt64
  var timeScale: Double
  var scenario: ScenarioKind

  /// `nil` unless the app was launched with `-TimelineSpike YES`.
  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> TimelineSpikeConfiguration? {
    guard defaults.bool(forKey: "TimelineSpike") else { return nil }
    let implementation =
      defaults.string(forKey: "TimelineImplementation").flatMap(TimelineImplementation.init(rawValue:)) ?? .naive
    let seed = defaults.string(forKey: "TimelineSeed").flatMap { UInt64($0) } ?? 1
    let timeScale =
      defaults.object(forKey: "TimelineTimeScale") == nil ? 1 : defaults.double(forKey: "TimelineTimeScale")
    let scenario = defaults.string(forKey: "TimelineScenario").flatMap(ScenarioKind.init(rawValue:)) ?? .full
    return TimelineSpikeConfiguration(
      implementation: implementation, seed: seed, timeScale: timeScale > 0 ? timeScale : 1, scenario: scenario)
  }
}

/// Hosts one timeline implementation for the spike. The scenario runner and probe attach to it.
struct TimelineSpikeScreen: View {
  let configuration: TimelineSpikeConfiguration
  @State private var store: TimelineStore

  init(configuration: TimelineSpikeConfiguration) {
    self.configuration = configuration
    _store = State(
      initialValue: TimelineStore(
        seed: configuration.seed, timeScale: configuration.timeScale,
        resolvesEnabled: configuration.scenario == .full))
  }

  var body: some View {
    NavigationStack {
      TimelineListView(store: store, implementation: configuration.implementation)
        .navigationTitle("Timeline")
        .navigationBarTitleDisplayMode(.inline)
    }
  }
}
