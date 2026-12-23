import SwiftUI

/// The tabs of the account shown, or the entry screen while there is none.
struct AppRootView: View {
  let makeBackend: @MainActor () -> any AccountBackend
  /// Made once, when the view first appears: making it opens the remembered account's store and sync.
  @State private var model: AppModel?

  var body: some View {
    Group {
      if let model { AppScreen(app: model) } else { ProgressView() }
    }
    .task {
      guard model == nil else { return }
      let model = AppModel(backend: makeBackend())
      self.model = model
      await model.launch()
    }
  }
}

/// What belongs to no account: the entry sheet over the one shown, the question before one is removed, and what a change
/// of accounts could not do.
private struct AppScreen: View {
  let app: AppModel

  var body: some View {
    Group {
      if let tabs = app.tabs {
        AccountTabs(app: app, tabs: tabs)
          // Another account is another screen: nothing a view keeps, a key being typed included, goes over to it.
          .id(ObjectIdentifier(tabs))
      } else {
        EntryView(model: app.entry, pictures: app.pictures)
      }
    }
    .sheet(isPresented: Binding(get: { app.isAdding }, set: { if !$0 { app.cancelAdding() } })) {
      EntryView(model: app.entry, pictures: app.pictures) { app.cancelAdding() }
        .interactiveDismissDisabled(app.entry.isOpening)
    }
    .alert(
      app.removing.map { Text("Remove \($0.title)?") } ?? Text(verbatim: ""),
      isPresented: Binding(get: { app.removing != nil }, set: { if !$0 { app.removing = nil } }),
      presenting: app.removing
    ) { entry in
      Button("Remove", role: .destructive) { Task { await app.remove(entry.account) } }
      Button("Cancel", role: .cancel) {}
    } message: { entry in
      Text(verbatim: entry.removalWarning)
    }
    .alert(
      app.problem?.title ?? "",
      isPresented: Binding(get: { app.problem != nil }, set: { if !$0 { app.problem = nil } }), presenting: app.problem
    ) { _ in
      Button("OK", role: .cancel) {}
    } message: {
      Text($0.message)
    }
  }
}

extension AppModel.Problem {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .notOpened: "The account was not opened"
    case .keyNotRemoved: "The account was not removed"
    case .notDone(_, let account): "Nothing was sent from \(account)"
    }
  }

  fileprivate var message: LocalizedStringKey {
    switch self {
    case .notOpened: "Its storage on this device could not be opened."
    case .keyNotRemoved:
      "Its key could not be removed from this device's Keychain, so nothing was deleted. Unlock the device and try again."
    case .notDone(let problem, _): "\(problem.message)"
    }
  }
}

struct AccountTabs: View {
  let app: AppModel
  @Bindable var tabs: AccountTabsModel
  /// The full-screen picture viewer, an overlay above the tabs (`MediaViewerOverlay`).
  @State private var viewer = MediaViewerPresenter()
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    TabView(selection: $tabs.selection) {
      Tab("Home", systemImage: "house", value: AccountTabsModel.Tab.home) {
        NavigationStack(path: $tabs.homePath) {
          HomeView(app: app, tabs: tabs)
            .pushedScreens(tabs, on: .home)
        }
      }
      Tab("Mentions", systemImage: "at", value: AccountTabsModel.Tab.mentions) {
        NavigationStack(path: $tabs.mentionsPath) {
          MentionsView(model: tabs.mentions, isCovered: !tabs.mentionsPath.isEmpty)
            .pushedScreens(tabs, on: .mentions)
        }
      }
      .badge(tabs.mentions.badge.map { Text(verbatim: $0) })
      // The badge alone is not read out.
      .accessibilityValue(tabs.mentions.badge.map { Text("\($0) new") } ?? Text(verbatim: ""))
      Tab("Messages", systemImage: "envelope", value: AccountTabsModel.Tab.messages) {
        NavigationStack(path: $tabs.messagesPath) {
          MessagesView(
            model: tabs.messages, openRequests: tabs.openMessageRequests, chooseRelays: tabs.openMessageRelays
          )
          .pushedScreens(tabs, on: .messages)
        }
      }
      .badge(tabs.messages.unread)
      .accessibilityValue(tabs.messages.unread > 0 ? Text("\(tabs.messages.unread) new") : Text(verbatim: ""))
      Tab("Profile", systemImage: "person.crop.circle", value: AccountTabsModel.Tab.profile) {
        NavigationStack(path: $tabs.profilePath) {
          ProfileView(model: tabs.profile)
            .pushedScreens(tabs, on: .profile)
        }
      }
      Tab("Settings", systemImage: "gearshape", value: AccountTabsModel.Tab.settings) {
        NavigationStack { SettingsView(app: app, model: tabs.settings) }
      }
      .badge(tabs.session.writer.notSent.count)
    }
    .environment(\.timelineOpenMedia, TimelineOpenMedia { [viewer] in viewer.item = $0 })
    .overlay { MediaViewerOverlay(presenter: viewer) }
    .presentsWriting(of: tabs.session.writer) { tabs.selection = .settings }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      tabs.mentions.appBecameActive()
      tabs.messages.appBecameActive()
    }
    // Each home sync gets its timeline, its mentions and the profiles: a restart with new settings starts another, and all are
    // built again. The key is `homeRunKey` alone: adding the selection would restart the runs on every tab switch, and
    // adding the key's changes Home's when only the messages need it.
    .task(id: tabs.homeRunKey) {
      async let home: Void = tabs.runHome()
      async let mentions: Void = tabs.runMentions()
      async let profile: Void = tabs.runProfile()
      async let pushed: Void = tabs.runPushed()
      async let mutes: Void = tabs.runMutes()
      _ = await (home, mentions, profile, pushed, mutes)
    }
    .task(id: tabs.messagesRunKey) { await tabs.runMessages() }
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
          case .conversation(let model): ConversationView(model: model)
          case .messageRequests(let model): MessageRequestsView(model: model)
          case .messageRelays(let model): OwnRelaysView(model: model)
          case nil: EmptyView()
          }
        }
        .opensScreens(tabs, on: tab)
      }
  }

  private func opensScreens(_ tabs: AccountTabsModel, on tab: AccountTabsModel.Tab) -> some View {
    environment(\.timelineOpenAuthor, TimelineOpenAuthor { tabs.open($0, on: tab) })
      .environment(\.timelineOpenNote, TimelineOpenNote { tabs.open(post: $0, on: tab) })
      .environment(\.openConversation, OpenConversation { tabs.open($0, on: tab) })
  }
}
