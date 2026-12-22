import Foundation
import Testing

extension Trait where Self == ConditionTrait {
  /// Tests that check the timeline's test tools (a workload fails under a mutant, the replay feeds what the workload
  /// feeds), not the app. They took over ten minutes of every CI run, so they run only where the tools change:
  /// `make test-timeline` turns them on.
  static var checksTheTestTools: Self {
    .enabled(
      if: ProcessInfo.processInfo.environment["TIMELINE_TOOL_CHECKS"] == "1", "Runs with make test-timeline")
  }
}
