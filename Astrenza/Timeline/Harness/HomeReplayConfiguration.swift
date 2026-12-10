// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import Foundation

  /// Launch configuration of the home replay (the real-data mode of the local gate), read from launch arguments, for
  /// example `-AstrenzaHomeReplay <dir> -TimelineSeeds 1-20 -TimelineInteractive YES`. The UI test runner writes one
  /// trace per seed into the directory (`HomeReplayTrace.fileName(seed:)`), and the app replays them one after
  /// another (`HomeReplayHarness`). Only in a debug build on the simulator, which can read the runner's directory.
  /// Read from the launch arguments only, never written.
  ///
  /// | Argument | Meaning |
  /// | --- | --- |
  /// | `-AstrenzaHomeReplay dir` | Show the home replay instead of the normal app; the traces are in `dir` |
  /// | `-TimelineSeeds 1-20` or `1,4,7` | Seeds replayed one after another in this launch |
  /// | `-TimelineInteractive YES` | XCUITest performs the real drags and flings; otherwise they are skipped |
  /// | `-TimelineReportName name` | Report file name in Documents (default `home-replay`) |
  /// | `-TimelineDumpSamples YES` | Include raw samples in the report file |
  /// | `-TimelineReportCopyDirectory dir` | Also write the report into this directory |
  struct HomeReplayConfiguration: Equatable {
    var traceDirectory: String
    var seeds: [UInt64]
    var interactive = false
    var reportName = "home-replay"
    var dumpSamples = false
    var reportCopyDirectory: String?

    /// `nil` unless the app was launched with `-AstrenzaHomeReplay <dir>` (a debug build on the simulator).
    static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> HomeReplayConfiguration? {
      #if targetEnvironment(simulator)
        guard let directory = defaults.string(forKey: "AstrenzaHomeReplay"), !directory.isEmpty else { return nil }
        let seeds = defaults.string(forKey: "TimelineSeeds").flatMap(TimelineSpikeConfiguration.parseSeeds) ?? [1]
        var configuration = HomeReplayConfiguration(traceDirectory: directory, seeds: seeds)
        configuration.interactive = defaults.bool(forKey: "TimelineInteractive")
        configuration.reportName = defaults.string(forKey: "TimelineReportName") ?? configuration.reportName
        configuration.dumpSamples = defaults.bool(forKey: "TimelineDumpSamples")
        configuration.reportCopyDirectory = defaults.string(forKey: "TimelineReportCopyDirectory")
        return configuration
      #else
        return nil
      #endif
    }
  }
#endif
