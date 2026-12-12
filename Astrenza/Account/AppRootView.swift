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
        NavigationStack(path: $tabs.homePath) {
          HomeView(session: tabs.session, model: tabs.home)
            .profileDestinations(session: tabs.session) { tabs.homePath.append($0) }
        }
      }
      Tab("Profile", systemImage: "person.crop.circle", value: AccountTabsModel.Tab.profile) {
        NavigationStack(path: $tabs.profilePath) {
          ProfileView(model: tabs.profile)
            .profileDestinations(session: tabs.session) { tabs.profilePath.append($0) }
        }
      }
      Tab("Settings", systemImage: "gearshape", value: AccountTabsModel.Tab.settings) {
        NavigationStack { SettingsView(model: tabs.settings, useAnotherAccount: useAnotherAccount) }
      }
    }
    // Each home sync gets its timeline and the account's profile: a restart with new settings starts another, and both
    // are built again. The key is `homeRunKey` alone: adding the selection would restart the runs on every tab switch.
    .task(id: tabs.homeRunKey) {
      async let home: Void = tabs.runHome()
      async let profile: Void = tabs.runProfile()
      _ = await (home, profile)
    }
  }
}

extension View {
  /// A row's author opens their profile on this navigation stack (`push`), and a pushed profile opens more the same way.
  func profileDestinations(session: AccountSession, push: @escaping @MainActor (ProfileRoute) -> Void) -> some View {
    environment(\.timelineOpenAuthor, TimelineOpenAuthor { push(ProfileRoute(author: $0)) })
      .navigationDestination(for: ProfileRoute.self) { route in
        PushedProfileView(session: session, author: route.author)
          .environment(\.timelineOpenAuthor, TimelineOpenAuthor { push(ProfileRoute(author: $0)) })
      }
  }
}
