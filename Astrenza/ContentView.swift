import SwiftUI

struct ContentView: View {
  private let spike = TimelineSpikeConfiguration.fromLaunchArguments()

  var body: some View {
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
