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
  /// The full-screen picture viewer, an overlay above the tabs (`MediaViewerOverlay`).
  @State private var viewer = MediaViewerPresenter()

  init(session: AccountSession, useAnotherAccount: @escaping () async -> Void) {
    self.useAnotherAccount = useAnotherAccount
    _tabs = State(initialValue: AccountTabsModel(session: session))
  }

  var body: some View {
    TabView(selection: $tabs.selection) {
      Tab("Home", systemImage: "house", value: AccountTabsModel.Tab.home) {
        NavigationStack(path: $tabs.homePath) {
          HomeView(session: tabs.session, model: tabs.home)
            .pushedScreens(tabs, on: .home)
        }
      }
      Tab("Profile", systemImage: "person.crop.circle", value: AccountTabsModel.Tab.profile) {
        NavigationStack(path: $tabs.profilePath) {
          ProfileView(model: tabs.profile)
            .pushedScreens(tabs, on: .profile)
        }
      }
      Tab("Settings", systemImage: "gearshape", value: AccountTabsModel.Tab.settings) {
        NavigationStack { SettingsView(model: tabs.settings, useAnotherAccount: useAnotherAccount) }
      }
      .badge(tabs.session.writer.notSent.count)
    }
    .environment(\.timelineOpenMedia, TimelineOpenMedia { [viewer] in viewer.item = $0 })
    .overlay { MediaViewerOverlay(presenter: viewer) }
    .presentsWriting(of: tabs.session.writer) { tabs.selection = .settings }
    // Each home sync gets its timeline and the profiles: a restart with new settings starts another, and all are
    // built again. The key is `homeRunKey` alone: adding the selection would restart the runs on every tab switch.
    .task(id: tabs.homeRunKey) {
      async let home: Void = tabs.runHome()
      async let profile: Void = tabs.runProfile()
      async let pushed: Void = tabs.runPushed()
      async let mutes: Void = tabs.runMutes()
      _ = await (home, profile, pushed, mutes)
    }
  }
}

extension View {
  /// A row's author opens their profile on `tab`'s navigation stack and a post its detail, and a pushed screen opens
  /// more the same way.
  func pushedScreens(_ tabs: AccountTabsModel, on tab: AccountTabsModel.Tab) -> some View {
    opensScreens(tabs, on: tab)
      .navigationDestination(for: PushedRoute.self) { route in
        Group {
          switch tabs.screen(for: route) {
          case .profile(let model): ProfileView(model: model)
          case .post(let model): PostDetailView(model: model)
          case nil: EmptyView()
          }
        }
        .opensScreens(tabs, on: tab)
      }
  }

  private func opensScreens(_ tabs: AccountTabsModel, on tab: AccountTabsModel.Tab) -> some View {
    environment(\.timelineOpenAuthor, TimelineOpenAuthor { tabs.open($0, on: tab) })
      .environment(\.timelineOpenNote, TimelineOpenNote { tabs.open(post: $0, on: tab) })
  }
}
