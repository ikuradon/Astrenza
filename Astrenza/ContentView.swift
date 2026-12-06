import SwiftUI

struct ContentView: View {
  private let spike = TimelineSpikeConfiguration.fromLaunchArguments()

  var body: some View {
    if let spike {
      TimelineSpikeScreen(configuration: spike)
    } else {
      VStack(spacing: 8) {
        Text(AppMetadata.displayName)
          .font(.largeTitle)
        Text("Core \(AppMetadata.coreVersion)")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      .padding()
    }
  }
}

#Preview {
  ContentView()
}
