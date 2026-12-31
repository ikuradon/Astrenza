import SwiftUI

/// "blazing fast™": how long the app's starts took, as they were measured (`LaunchClock`).
struct StartTimesView: View {
  let farSide: FarSide
  @State private var diary = LaunchDiary()
  @State private var asks = false

  /// With hundredths, and never fewer than it took.
  static func words(_ seconds: Double) -> LocalizedStringResource {
    LocalizedStringResource(
      "\(seconds.formatted(.launchSeconds)) s", comment: "A number of seconds, as 0.8 s")
  }

  var body: some View {
    Form {
      if let best = diary.best, let median = diary.median {
        Section {
          LabeledContent("The quickest start ever") { Text(Self.words(best)) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("starts.best")
          LabeledContent("Median of the last ones") { Text(Self.words(median)) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("starts.median")
        }
        Section {
          StartBars(starts: diary.starts)
        } header: {
          Text("The last starts")
        } footer: {
          Text(
            """
            From the moment the app is opened until Home's posts stand, each one measured. The newest is on the right. \
            The numbers stay on this iPhone.
            """)
        }
        Section {
          Button("Forget them", role: .destructive) { asks = true }.accessibilityIdentifier("starts.forget")
        }
      } else {
        Section {
          Text("Nothing measured yet. Open the app a few times.")
        }
      }
    }
    .navigationTitle("blazing fast™")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { diary = farSide.diary }
    .alert("Forget how fast the app was?", isPresented: $asks) {
      Button("Forget", role: .destructive) {
        farSide.forgetStarts()
        diary = farSide.diary
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The quickest start ever goes too, and none of them comes back.")
    }
  }
}

/// A bar for each start, the oldest first; the quickest of them has the app's colour.
private struct StartBars: View {
  let starts: [Double]
  @ScaledMetric private var height = 96.0

  var body: some View {
    let (slowest, quickest) = (starts.max() ?? 1, starts.min() ?? 0)
    HStack(alignment: .bottom, spacing: 3) {
      ForEach(Array(starts.enumerated()), id: \.offset) { _, seconds in
        RoundedRectangle(cornerRadius: 2)
          .fill(seconds == quickest ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .frame(maxWidth: 24)
          .frame(height: max(height * seconds / max(slowest, 0.01), 2))
      }
    }
    .frame(maxWidth: .infinity, minHeight: height, alignment: .bottom)
    .padding(.vertical, 8)
    .accessibilityElement()
    .accessibilityLabel(
      Text(
        "Between \(quickest.formatted(.launchSeconds)) and \(slowest.formatted(.launchSeconds)) seconds",
        comment: "VoiceOver, for the bars of the last starts: the quickest and the slowest")
    )
    .accessibilityIdentifier("starts.bars")
  }
}
