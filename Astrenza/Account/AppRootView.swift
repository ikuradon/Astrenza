import SwiftUI

/// The entry screen, or the account's tabs once an account is confirmed.
struct AppRootView: View {
  let makeBackend: @MainActor () -> any AccountBackend
  /// Made once, when the view first appears: making it opens the remembered account's store and sync.
  @State private var model: AppModel?

  var body: some View {
    Group {
      switch model?.screen {
      case nil:
        ProgressView()
      case .entry(let entry):
        EntryView(model: entry)
      case .account(let session):
        AccountTabs(session: session) { await model?.useAnotherAccount() }
          .id(ObjectIdentifier(session))
      }
    }
    .task {
      guard model == nil else { return }
      let model = AppModel(backend: makeBackend())
      self.model = model
      await model.launch()
    }
  }
}

struct AccountTabs: View {
  let session: AccountSession
  let useAnotherAccount: () async -> Void
  @State private var settings: SettingsModel
  @State private var home: HomeTimelineModel

  init(session: AccountSession, useAnotherAccount: @escaping () async -> Void) {
    self.session = session
    self.useAnotherAccount = useAnotherAccount
    _settings = State(initialValue: SettingsModel(session: session))
    _home = State(initialValue: HomeTimelineModel(session: session))
  }

  var body: some View {
    TabView {
      Tab("Home", systemImage: "house") {
        NavigationStack { HomeView(session: session, model: home) }
      }
      Tab("Settings", systemImage: "gearshape") {
        NavigationStack { SettingsView(model: settings, useAnotherAccount: useAnotherAccount) }
      }
    }
    // Each home sync gets its timeline: a restart with new settings starts another, and the timeline is built again.
    .task(id: session.homeStarts) {
      guard session.homeStarts > 0 else { return }
      await home.run()
    }
  }
}
