import SwiftUI
import Sync

/// The Home tab until the timeline comes (M2b-6b): the sync's status in a plain list. Pull to refresh asks every
/// route for its newest page.
struct HomeStatusView: View {
  let session: AccountSession

  var body: some View {
    let status = HomeStatus(session.state)
    List {
      if let problem = session.syncProblem {
        Section {
          Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
      }
      Section("Sync") {
        LabeledContent("Discovery", value: status.discovery)
          .accessibilityIdentifier("home.discovery")
        LabeledContent("Plan", value: status.plan ?? "Not planned yet")
        if let coverage = status.coverage { Text(coverage) }
        LabeledContent("Newest events", value: "\(status.newestEvents)")
          .accessibilityIdentifier("home.events")
        if let paused = status.paused { Text(paused).foregroundStyle(.orange) }
      }
      Section {
        NavigationLink("Relay diagnostics") { DiagnosticsView(session: session) }
      } footer: {
        Text("The timeline comes here in a later version.")
      }
    }
    .refreshable { await session.resume() }
    .navigationTitle("Home")
  }
}
