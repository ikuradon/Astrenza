import SwiftUI

/// "Play it now": a start over the page it was asked for on, which it gives way to as it does to Home. Home stands in it
/// when it did at the last start that was measured, so every number it says is a true one.
struct PlayedStart: View {
  let end: () -> Void
  @State private var launch: LaunchRun
  @State private var stands = false

  init(plan: LaunchPlan, end: @escaping () -> Void) {
    self.end = end
    // Nothing is written down of it.
    _launch = State(initialValue: LaunchRun(plan: plan, moment: nil, defaults: nil))
  }

  var body: some View {
    LaunchCoverView(launch: launch)
      .presentationBackground(.clear)
      .task(id: stands) { await launch.follow(stands ? .opened(isSettled: true) : .opening) }
      .task {
        let seconds = launch.plan?.played?.seconds
        try? await Task.sleep(for: .seconds(seconds ?? 0))
        launch.homeStands(after: seconds)
        stands = true
      }
      .onChange(of: launch.cover.look) { _, look in if look == .gone { end() } }
  }
}
