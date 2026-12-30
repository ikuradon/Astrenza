import HomeTimeline
import SwiftUI
import Sync
import SyncCore
import TimelineSources

/// The Home tab: the home timeline (`HomeTimelineModel`), with the unread pill and pull-to-refresh. The sync's status lives in
/// the diagnostics (toolbar); a sync problem, a pause or a store that cannot be read shows in a banner over the bottom
/// of the timeline, an overlay that changes no row's layout (decision 0002, M2b-6b). The button that opens the composer
/// is beside it (`HomeBottomBar`), the accounts are at the top left (`AccountSwitcher`), and the title is the menu of the
/// timelines that show in Home's place (`TimelineMenu`).
struct HomeView: View {
  let app: AppModel
  let tabs: AccountTabsModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    let (session, model) = (tabs.session, tabs.home)
    let status = HomeStatus(session.state)
    Group {
      if let source = model.source {
        // A restarted sync's source is another list: the list never keeps a stopped source.
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
          .overlay {
            if let condition = model.timeline?.condition { NothingFits(source: source, condition: condition) }
          }
      } else if Self.showsLoadingCard(session.state) {
        LoadingNote(
          Self.lookedFor(session.state.discovery), share: LoadingShare(session.state.discovery.answers)
        )
        .accessibilityIdentifier("home.discovery")
      } else if model.looksForPeople {
        LoadingNote(
          Self.lookedFor(model.timeline?.subject), share: LoadingShare(model.own?.state.discovery.answers)
        )
        .accessibilityIdentifier("home.people")
      } else if model.problem == nil, session.syncProblem == nil {
        OpeningPosts()
      } else {
        Color.clear
      }
    }
    .overlay(alignment: .bottom) {
      HomeBottomBar(
        session: session, timeline: model, problem: Self.banner(session: session, status: status, model: model),
        notice: tabs.timelines.notice(notice(of: model)), putAway: tabs.timelines.putAway)
    }
    .toolbar {
      ToolbarItem(placement: .topBarLeading) { AccountSwitcher(app: app, tabs: tabs) }
      ToolbarItem(placement: .principal) { TimelineMenu(timelines: tabs.timelines) }
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          DiagnosticsView(session: session, timeline: model)
        } label: {
          Label("Relay diagnostics", systemImage: "antenna.radiowaves.left.and.right")
        }
        .accessibilityIdentifier("home.diagnostics")
      }
    }
    .navigationTitle(tabs.timelines.title)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { model.appeared() }
    .onDisappear { tabs.homeDisappeared() }
    // The switcher shows the account's name and picture, also once its first profile arrived.
    .task(id: session.state.discovery.account) { await app.refreshAccounts() }
    .task(id: session.homeStarts) { await app.refreshAccounts() }
    .task(id: ObjectIdentifier(model)) { await model.savePositionWhileShown() }
    // Looking for the people found the person's profile too.
    .onChange(of: model.looksForPeople) { if !model.looksForPeople { tabs.timelines.readNames() } }
    // The reading position is saved when the app leaves the foreground (UX-2); a follows swap that waits rebuilds the
    // timeline once the app is in the background.
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { model.savePosition() }
      model.sceneChanged(background: phase == .background)
    }
  }

  private func notice(of model: HomeTimelineModel) -> SearchTimelineNotice? {
    model.own.flatMap { SearchTimelineNotice($0.state, of: model.timeline?.subject) }
  }

  /// What a first opening waits for: whom the account follows, then where those write and who they are.
  static func lookedFor(_ discovery: DiscoveryState) -> LocalizedStringKey {
    switch discovery.phase {
    case .idle, .finished, .running(.idle), .running(.account): "Looking for the people you follow"
    case .running: "Looking for the relays of the people you follow"
    }
  }

  private static func lookedFor(_ subject: TimelineSubject?) -> LocalizedStringKey {
    if case .list = subject { "Looking for the list" } else { "Looking for the people they follow" }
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

/// In the place of a list whose posts are on their way: nothing as long as that is quick, then what is waited for. Under
/// the cover of a launch it waits as long, so it is there when that one goes.
private struct OpeningPosts: View {
  @State private var isLate = false

  var body: some View {
    ZStack {
      Color.clear
      if isLate { LoadingNote("Opening your posts").accessibilityIdentifier("home.opening") }
    }
    .task {
      try? await Task.sleep(for: LaunchCover.Times.planet)
      isLate = !Task.isCancelled
    }
  }
}

/// A timeline with conditions that shows no post, once its last row stopped to look for one: it says what it is narrowed
/// to. A view of its own, since it reads the rows, which change with every batch.
private struct NothingFits: View {
  let source: HomeTimelineSource
  let condition: HomeCondition

  var body: some View {
    if case .end(let end) = source.rows.last?.content, !end.isLoading, !source.rows.contains(where: \.content.isPost) {
      ContentUnavailableView {
        Label("No post to show", systemImage: "line.3.horizontal.decrease")
      } description: {
        Text("Narrowed to: \(condition.title)")
      }
      // Over the line below the last row, which large text reaches.
      .fixedSize(horizontal: false, vertical: true)
      .background(.background)
      // A pull and the end row work through it.
      .allowsHitTesting(false)
      .accessibilityIdentifier("home.nothingFits")
    }
  }
}
