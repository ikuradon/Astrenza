import SwiftUI
import TimelineSources

/// The tabs of the account shown, or the entry screen while there is none.
struct AppRootView: View {
  /// Made once, when the view first appears: making it opens the remembered account's store and sync.
  @State private var model: AppModel?
  /// Another app opened it before there was a model.
  @State private var early: NostrLink?

  var body: some View {
    Group {
      if let model { AppScreen(app: model) } else { Color.clear }
    }
    .coveredAtLaunch(model)
    .looks(as: model?.preferences ?? .shared)
    .task {
      guard model == nil else { return }
      let model = AppModel(alerts: AppParts.alerts)
      self.model = model
      if let early { model.links.opened(early) }
      await model.launch()
    }
    .onOpenURL { url in
      // Read at once, so that nothing holds its text.
      let link = NostrLink(url.absoluteString)
      if let model { model.links.opened(link) } else { early = link }
    }
  }
}

private struct AppScreen: View {
  let app: AppModel
  @Environment(\.scenePhase) private var scenePhase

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
    .modifier(AppDialogs(app: app, isCovered: app.tabs?.isShowingSettings == true))
    .presentsNotices(of: app.links)
    // For the sheets too.
    .environment(\.openSheets, app.sheets)
    // Leaving the app cancels it between two steps.
    .task(id: scenePhase) { if scenePhase == .active { await app.storage.cleanUpDaily() } }
    .task(id: scenePhase) { await app.dataUse.follow(isActive: scenePhase == .active) }
    // Whoever was told to make room does it outside the app, or leaves the app after it.
    .onChange(of: scenePhase) {
      app.backend.draftKeepers.retry()
      switch scenePhase {
      case .active: Task { await app.alerts.appCame() }
      case .background: Task { await app.alerts.appLeft() }
      default: break
      }
    }
  }
}

/// What belongs to no account: the entry sheet over the one shown, the question before one is removed, and what a change
/// of accounts could not do. Once over the tabs and once over the settings: nothing under an open sheet can show over it.
private struct AppDialogs: ViewModifier {
  let app: AppModel
  /// The settings are open over this one.
  var isCovered = false

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: Binding(get: { !isCovered && app.isAdding }, set: { if !$0 { app.cancelAdding() } })) {
        EntryView(model: app.entry, pictures: app.pictures) { app.cancelAdding() }
          .interactiveDismissDisabled(app.entry.isOpening)
      }
      .alert(
        app.removing.map { Text("Remove \($0.title)?") } ?? Text(verbatim: ""),
        isPresented: Binding(get: { !isCovered && app.removing != nil }, set: { if !$0 { app.removing = nil } }),
        presenting: app.removing
      ) { entry in
        Button("Remove", role: .destructive) { Task { await app.remove(entry.account) } }
        Button("Cancel", role: .cancel) {}
      } message: { entry in
        Text(verbatim: entry.removalWarning)
      }
      .alert(
        app.problem.map { Text($0.title) } ?? Text(verbatim: ""),
        isPresented: Binding(get: { !isCovered && app.problem != nil }, set: { if !$0 { app.problem = nil } }),
        presenting: app.problem
      ) { _ in
        Button("OK", role: .cancel) {}
      } message: {
        $0.message
      }
  }
}

extension AppModel.Problem {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .notOpened: "The account was not opened"
    case .keyNotRemoved: "The account was not removed"
    case .notDone(.draftNotKept, let account): "A draft from \(account) was not saved"
    case .notDone(_, let account): "Nothing was sent from \(account)"
    }
  }

  fileprivate var message: Text {
    switch self {
    case .notOpened: Text("Its storage on this device could not be opened.")
    case .keyNotRemoved:
      Text(
        """
        This device's Keychain did not delete everything, so the account stays. Unlock the device and try again. If \
        you keep the account, its wallet and preview server may have to be connected again.
        """)
    case .notDone(let problem, _): Text(verbatim: problem.message)
    }
  }
}

struct AccountTabs: View {
  let app: AppModel
  @Bindable var tabs: AccountTabsModel
  /// The full-screen viewer, an overlay above the tabs (`MediaViewerOverlay`).
  @State private var viewer: MediaViewerPresenter
  @Environment(\.scenePhase) private var scenePhase

  init(app: AppModel, tabs: AccountTabsModel) {
    self.app = app
    self.tabs = tabs
    _viewer = State(initialValue: MediaViewerPresenter(videos: app.videos))
  }

  var body: some View {
    TabView(selection: Binding(get: { tabs.selection }, set: { tabs.tapped($0) })) {
      ForEach(app.preferences.tabs, id: \.self) { tab in
        Tab(tab.title, systemImage: tab.symbol, value: tab) { screen(of: tab) }
          .badge(badge(of: tab).map { Text(verbatim: $0) })
          // The badge alone is not read out.
          .accessibilityValue(spokenBadge(of: tab))
      }
    }
    .environment(\.timelineOpenMedia, TimelineOpenMedia { [viewer] in viewer.open($0) })
    .overlay { MediaViewerOverlay(presenter: viewer) }
    .onChange(of: tabs.openedAlerts) { viewer.close() }
    .presentsReactions(of: tabs.people.model?.source, closed: tabs.people.closed)
    // For that sheet: a screen of a tab has its own.
    .environment(\.timelineOpenAuthor, TimelineOpenAuthor { [tabs] in tabs.open($0, on: tabs.selection) })
    .environment(\.showSettings, ShowSettings { [tabs] in tabs.showSettings($0) })
    .environment(\.alerts, app.alerts)
    .presentsWriting(of: tabs.session.writer, isCovered: tabs.isShowingSettings) { tabs.showSettings($0) }
    .presentsEmojiSets(of: tabs.session.writer, people: tabs.messages.people)
    .sheet(isPresented: $tabs.isShowingSettings) {
      SettingsView(app: app, tabs: tabs)
        .modifier(AppDialogs(app: app))
        .modifier(WritingDialogs(writer: tabs.session.writer))
    }
    .presentsGuestReply(of: app)
    .announcesTimelines(tabs.timelines, isCovered: tabs.isShowingSettings) { tabs.showHome($0) }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background {
        Task { await tabs.session.keptLinks.save() }
        Task { await tabs.messages.appLeft() }
      }
      guard phase == .active else { return }
      tabs.session.mediaServer.appBecameActive()
      tabs.mentions.appBecameActive()
      tabs.messages.appBecameActive()
    }
    // Each home sync gets its timeline, its mentions and the profiles: a restart with new settings starts another, and all are
    // built again. The key is `homeRunKey` alone: adding the selection would restart the runs on every tab switch, and
    // adding the key's changes Home's when only the messages need it.
    .task(id: tabs.homeRunKey) {
      async let home: Void = tabs.runHome()
      async let mentions: Void = tabs.runMentions()
      async let search: Void = tabs.runSearch()
      async let profile: Void = tabs.runProfile()
      async let pushed: Void = tabs.runPushed()
      async let mutes: Void = tabs.runMutes()
      _ = await (home, mentions, search, profile, pushed, mutes)
    }
    .task(id: tabs.messagesRunKey) { await tabs.runMessages() }
    // Last, so that the sheets and the full screen load by it too.
    .environment(\.pictureRoute, tabs.session.mediaServer.route)
  }

  @ViewBuilder private func screen(of tab: AccountTabsModel.Tab) -> some View {
    switch tab {
    case .home:
      NavigationStack(path: $tabs.homePath) {
        HomeView(app: app, tabs: tabs)
          .pushedScreens(tabs, on: .home)
      }
      .editsTimelines(tabs.timelines, people: tabs.messages.people)
    case .mentions:
      NavigationStack(path: $tabs.mentionsPath) {
        MentionsView(model: tabs.mentions, isCovered: !tabs.mentionsPath.isEmpty, taps: tabs.taps[.mentions])
          .pushedScreens(tabs, on: .mentions)
      }
    case .messages:
      NavigationStack(path: $tabs.messagesPath) {
        MessagesView(
          model: tabs.messages, openRequests: tabs.openMessageRequests, chooseRelays: tabs.openMessageRelays,
          taps: tabs.taps[.messages]
        )
        .pushedScreens(tabs, on: .messages)
      }
    case .search:
      NavigationStack(path: $tabs.searchPath) {
        SearchView(model: tabs.search, timelines: tabs.timelines, taps: tabs.taps[.search])
          .pushedScreens(tabs, on: .search)
      }
    case .profile:
      NavigationStack(path: $tabs.profilePath) {
        ProfileView(model: tabs.profile, timelines: tabs.timelines, taps: tabs.taps[.profile])
          .pushedScreens(tabs, on: .profile)
      }
    }
  }

  private func badge(of tab: AccountTabsModel.Tab) -> String? {
    switch tab {
    case .mentions: return tabs.mentions.badge
    case .messages: return tabs.messages.unread > 0 ? tabs.messages.unread.formatted() : nil
    // A dot. Home itself has the pill, and asks nobody here how many there are.
    case .home: return tabs.selection != .home && tabs.home.source?.hasNew == true ? "" : nil
    case .search, .profile: return nil
    }
  }

  private func spokenBadge(of tab: AccountTabsModel.Tab) -> Text {
    switch badge(of: tab) {
    case ""?: Text("New posts", comment: "VoiceOver, the tab Home: it has a dot")
    case let count?: Text("\(count) new")
    case nil: Text(verbatim: "")
    }
  }
}

/// Opens the settings, in a sheet over the tabs, at the page that is meant or at the first one.
struct ShowSettings {
  let handler: @MainActor (SettingsPage?) -> Void
}

extension EnvironmentValues {
  /// Nil in the settings themselves, and in lists without an account.
  @Entry var showSettings: ShowSettings?
}

extension View {
  /// A row's author opens their profile on `tab`'s navigation stack, a post its detail and a hashtag its list, and a
  /// pushed screen opens more the same way.
  func pushedScreens(_ tabs: AccountTabsModel, on tab: AccountTabsModel.Tab) -> some View {
    opensScreens(tabs, on: tab)
      // The others have a place for it beside their button.
      .signerBanner(tab == .search ? tabs.session.writer.remote : nil, tellsOfRelays: true)
      .navigationDestination(for: PushedRoute.self) { route in
        Group {
          let screen = tabs.screen(for: route)
          switch screen {
          case .profile(let model): ProfileView(model: model, timelines: tabs.timelines)
          case .post(let model): PostDetailView(model: model)
          case .conversation, .messageRequests, .messageRelays: messageScreen(screen)
          case .hashtag(let model, let hashtag):
            HashtagView(model: model, hashtag: hashtag, timelines: tabs.timelines)
          case .pins, .followed, .collected, .quotes, .search: listScreen(screen, tabs)
          case .narrowed(let narrowed): NarrowedTimelineView(tabs: tabs, narrowed: narrowed)
          case .diagnostics: DiagnosticsView(session: tabs.session, timeline: tabs.home) { tabs.open($0) }
          case .unrouted(let group):
            UnroutedPeopleView(group: group, people: tabs.messages.people) { tabs.open($0, on: tab) }
          case nil: EmptyView()
          }
        }
        .opensScreens(tabs, on: tab)
        .signerBanner(route.hasSignerBanner ? nil : tabs.session.writer.remote, tellsOfRelays: true)
      }
  }

  @ViewBuilder private func listScreen(_ screen: PushedScreen?, _ tabs: AccountTabsModel) -> some View {
    switch screen {
    case .pins(let model): PinnedPostsView(model: model)
    case .followed(let model): FollowedPeopleView(model: model, people: tabs.messages.people)
    case .collected(let model): CollectedPostsView(model: model)
    case .quotes(let model): PostQuotesView(model: model)
    case .search(let model): SearchView(model: model, timelines: tabs.timelines)
    default: EmptyView()
    }
  }

  @ViewBuilder private func messageScreen(_ screen: PushedScreen?) -> some View {
    switch screen {
    case .conversation(let model): ConversationView(model: model)
    case .messageRequests(let model): MessageRequestsView(model: model)
    case .messageRelays(let model): OwnRelaysView(model: model)
    default: EmptyView()
    }
  }

  private func opensScreens(_ tabs: AccountTabsModel, on tab: AccountTabsModel.Tab) -> some View {
    environment(\.timelineOpenAuthor, TimelineOpenAuthor { tabs.open($0, on: tab) })
      .environment(\.timelineOpenNote, TimelineOpenNote { tabs.open(post: $0, hints: $1, on: tab) })
      .environment(\.openConversation, OpenConversation { tabs.open($0, on: tab) })
      .environment(\.timelineOpenHashtag, TimelineOpenHashtag { tabs.open(hashtag: $0, on: tab) })
  }
}
