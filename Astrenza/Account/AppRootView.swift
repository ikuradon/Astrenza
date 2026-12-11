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
  let useAnotherAccount: () async -> Void
  @State private var tabs: AccountTabsModel

  init(session: AccountSession, useAnotherAccount: @escaping () async -> Void) {
    self.useAnotherAccount = useAnotherAccount
    _tabs = State(initialValue: AccountTabsModel(session: session))
  }

  var body: some View {
    TabView(selection: $tabs.selection) {
      Tab("Home", systemImage: "house", value: AccountTabsModel.Tab.home) {
        NavigationStack { HomeView(session: tabs.session, model: tabs.home) }
      }
      Tab("Settings", systemImage: "gearshape", value: AccountTabsModel.Tab.settings) {
        NavigationStack { SettingsView(model: tabs.settings, useAnotherAccount: useAnotherAccount) }
      }
    }
    // Each home sync gets its timeline: a restart with new settings starts another, and the timeline is built again.
    // The key is `homeRunKey` alone: adding the selection would restart Home's run on every tab switch.
    .task(id: tabs.homeRunKey) { await tabs.runHome() }
  }
}
