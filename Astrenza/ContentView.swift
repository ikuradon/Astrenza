import SwiftUI

struct ContentView: View {
  private let spike = TimelineSpikeConfiguration.fromLaunchArguments()
  #if DEBUG
    /// The real-data mode of the local gate: no account session, store or keychain (decision 0002, M2b-6b part 2).
    private let homeReplay = HomeReplayConfiguration.fromLaunchArguments()
  #endif

  var body: some View {
    #if DEBUG
      if let homeReplay {
        HomeReplayScreen(configuration: homeReplay)
      } else {
        app
      }
    #else
      app
    #endif
  }

  @ViewBuilder private var app: some View {
    if let spike {
      TimelineSpikeScreen(configuration: spike)
    } else {
      AppRootView(makeBackend: Self.makeBackend)
    }
  }

  /// The live accounts, or in a debug build the synthetic fixture the UI tests launch with.
  @MainActor private static func makeBackend() -> any AccountBackend {
    #if DEBUG
      if let fixture = FixtureAccountBackend.fromLaunchArguments() { return fixture }
    #endif
    return LiveAccountBackend()
  }
}

#Preview {
  ContentView()
}
