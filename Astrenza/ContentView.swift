import SwiftUI

struct ContentView: View {
  var body: some View {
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

#Preview {
  ContentView()
}
