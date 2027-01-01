import SwiftUI

struct ContentView: View {
  #if DEBUG
    /// The spike harness and the anchor probe: debug builds only. A Release build does not compile their sources
    /// (`EXCLUDED_SOURCE_FILE_NAMES`), so no launch argument can open them there (decision 0002, "Release harness").
    private let spike = TimelineSpikeConfiguration.fromLaunchArguments()
    /// The real-data mode of the local gate: no account session, store or keychain (decision 0002, M2b-6b part 2).
    private let homeReplay = HomeReplayConfiguration.fromLaunchArguments()
  #endif

  var body: some View {
    #if DEBUG
      if let homeReplay {
        HomeReplayScreen(configuration: homeReplay)
      } else if let spike {
        TimelineSpikeScreen(configuration: spike)
      } else {
        app
      }
    #else
      app
    #endif
  }

  private var app: some View {
    AppRootView()
  }
}

/// What the app has once, made by whoever needs it first: its window, or iOS, which may start the app in the background
/// to look for news and open none. Two backends would open every account's store twice.
@MainActor
enum AppParts {
  static let alerts = Alerts(backend: makeBackend(), center: SystemAlertCenter(), schedule: .system)

  /// The live accounts, or in a debug build the synthetic fixture the UI tests launch with.
  private static func makeBackend() -> any AccountBackend {
    #if DEBUG
      if let fixture = FixtureAccountBackend.fromLaunchArguments() {
        FixtureAnimations.countOnce()
        return fixture
      }
    #endif
    return LiveAccountBackend()
  }
}

#Preview {
  ContentView()
}
