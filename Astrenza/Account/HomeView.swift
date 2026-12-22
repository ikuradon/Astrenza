import SwiftUI
import Sync

/// The Home tab: the home timeline (`HomeTimelineModel`), with the unread pill and pull-to-refresh. The sync's status lives in
/// the diagnostics (toolbar); a sync problem, a pause or a store that cannot be read shows in a banner over the bottom
/// of the timeline, an overlay that changes no row's layout (decision 0002, M2b-6b).
struct HomeView: View {
  let session: AccountSession
  let model: HomeTimelineModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    let status = HomeStatus(session.state)
    Group {
      if let source = model.source {
        // A restarted sync's source is another list: the list never keeps a stopped source.
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
          .overlay {
            if source.rows.isEmpty {
              Text("No posts stored yet. Pull to refresh.")
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
                .accessibilityIdentifier("home.empty")
            }
          }
      } else if Self.showsLoadingCard(session.state) {
        VStack(spacing: 12) {
          ProgressView()
          Text("Discovery: \(status.discovery)")
            .font(.callout)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("home.discovery")
        }
      } else {
        Color.clear
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = Self.banner(session: session, status: status, model: model) {
        NavigationLink {
          DiagnosticsView(session: session)
        } label: {
          Label(problem, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .lineLimit(2)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thickMaterial, in: .rect(cornerRadius: 12))
        }
        .tint(.primary)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityIdentifier("home.problem")
      }
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          DiagnosticsView(session: session)
        } label: {
          Label("Relay diagnostics", systemImage: "antenna.radiowaves.left.and.right")
        }
        .accessibilityIdentifier("home.diagnostics")
      }
    }
    .navigationTitle("Home")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
    .task { await model.savePositionWhileShown() }
    // The reading position is saved when the app leaves the foreground (UX-2); a follows swap that waits rebuilds the
    // timeline once the app is in the background.
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { model.savePosition() }
      model.sceneChanged(background: phase == .background)
    }
  }

  /// The loading card stands in for the timeline only while no discovery result is in use: with the stored snapshot
  /// at launch the timeline comes as soon as its first page is read (decision 0002, M2b-L).
  nonisolated static func showsLoadingCard(_ state: SyncState) -> Bool { state.discovery.phase != .finished }

  /// What the banner says, most serious first: the sync could not restart, the store cannot be read, the sync is
  /// paused or most relays fail.
  static func banner(session: AccountSession, status: HomeStatus, model: HomeTimelineModel) -> String? {
    session.syncProblem ?? model.problem ?? status.paused
  }
}
