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

  init(session: AccountSession, useAnotherAccount: @escaping () async -> Void) {
    self.session = session
    self.useAnotherAccount = useAnotherAccount
    _settings = State(initialValue: SettingsModel(session: session))
  }

  var body: some View {
    TabView {
      Tab("Home", systemImage: "house") {
        NavigationStack { HomeStatusView(session: session) }
      }
      Tab("Settings", systemImage: "gearshape") {
        NavigationStack { SettingsView(model: settings, useAnotherAccount: useAnotherAccount) }
      }
    }
  }
}
