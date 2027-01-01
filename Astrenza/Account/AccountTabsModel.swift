import Compose
import HomeTimeline
import NostrKit
import Observation
import TimelineSources

/// A profile, a post's detail, a hashtag's list or a screen of the messages pushed on a tab's navigation stack, and the
/// push's number (the same author pushed twice is two screens, each with its model).
struct PushedRoute: Hashable {
  enum Target: Hashable {
    case profile(PublicKey)
    case post(PostName)
    case conversation(Conversation)
    case messageRequests
    case messageRelays
    /// In lower case, as its tag is written (NIP-24).
    case hashtag(String)
    /// A list that the person's profile opens.
    case page(ProfilePage, of: PublicKey)
    /// The posts that quote it.
    case quotes(EventID)
    /// Fewer posts of the timeline in the Home tab, for a moment.
    case narrowed
    /// The search in that timeline.
    case timelineSearch
    case diagnostics
    case unrouted(UnroutedPeople)
  }

  let target: Target
  let number: Int

  /// The screen has a place of its own for the remote signer's banner.
  var hasSignerBanner: Bool {
    switch target {
    case .conversation, .profile, .hashtag, .narrowed: true
    case .post, .messageRequests, .messageRelays, .page, .quotes, .timelineSearch, .diagnostics, .unrouted: false
    }
  }
}

/// The model of a pushed screen.
enum PushedScreen {
  case profile(ProfileTimelineModel)
  case post(PostDetailModel)
  case conversation(ConversationModel)
  /// Screens over what lives with the tabs: they run nothing of their own.
  case messageRequests(MessagesModel)
  case messageRelays(OwnRelaysModel)
  case hashtag(ProfileTimelineModel, String)
  case pins(PinnedPostsModel)
  case followed(FollowedPeople)
  case collected(CollectedPostsModel)
  case quotes(PostQuotesModel)
  case search(SearchModel)
  case narrowed(NarrowedTimeline)
  case diagnostics
  case unrouted(UnroutedPeople)

  @MainActor func run() async {
    switch self {
    case .profile(let model), .hashtag(let model, _): await model.run()
    case .post(let model): await model.run()
    case .pins(let model): await model.run()
    case .collected(let model): await model.run()
    case .quotes(let model): await model.run()
    case .search(let model): await model.run()
    case .narrowed(let narrowed): await narrowed.run()
    case .conversation, .messageRequests, .messageRelays, .followed, .diagnostics, .unrouted: break
    }
  }

  @MainActor func setMutes(_ rules: MuteRules) {
    switch self {
    case .profile(let model), .hashtag(let model, _): model.setMutes(rules)
    case .post(let model): model.setMutes(rules)
    case .pins(let model): model.setMutes(rules)
    case .collected(let model): model.setMutes(rules)
    case .quotes(let model): model.setMutes(rules)
    case .search(let model): model.setMutes(rules)
    case .narrowed(let narrowed): narrowed.model.setMutes(rules)
    // The messages were read again without the people muted.
    case .conversation, .messageRequests, .messageRelays, .followed, .diagnostics, .unrouted: break
    }
  }
}

/// The account's tabs: the one shown, each tab's pushed screens, and their models, made once for the session and kept
/// while the account is open, so another tab and back keeps Home's timeline and the account's profile, their lists and
/// their pending changes. The models of the pushed screens live here too, as long as their route is on a stack: a screen
/// pushed over one, or another tab, does not end it. Every model runs once per home sync (`homeRunKey`), never because
/// the tab shown changed.
@MainActor @Observable
final class AccountTabsModel {
  /// In their default order; the names are what is stored of the user's (`TabOrder`).
  enum Tab: String, CaseIterable {
    case home
    case mentions
    case messages
    case search
    case profile
  }

  var selection = Tab.home
  /// The list on the first screen of each.
  @ObservationIgnored let taps = Dictionary(uniqueKeysWithValues: Tab.allCases.map { ($0, TabTaps()) })
  /// The settings are open, in a sheet over the tabs. Their model stays when it closes, with every change not saved yet.
  var isShowingSettings = false
  /// Their pages that are open, for `showSettings(_:)`.
  var settingsPath: [SettingsPage] = []
  /// Counts the notifications that were tapped: a picture over the tabs makes way for what they open.
  var openedAlerts = 0
  /// The screens pushed on each tab's navigation stack.
  var homePath: [PushedRoute] = [] { didSet { dropPopped() } }
  var mentionsPath: [PushedRoute] = [] { didSet { dropPopped() } }
  var messagesPath: [PushedRoute] = [] { didSet { dropPopped() } }
  var searchPath: [PushedRoute] = [] { didSet { dropPopped() } }
  var profilePath: [PushedRoute] = [] { didSet { dropPopped() } }
  /// Home, or the user's own timeline shown in its place (`AccountTabsModel+Timelines.swift`).
  var home: HomeTimelineModel
  let timelines: TimelinesModel
  @ObservationIgnored var homeRun: Task<Void, Never>?
  /// The place of the timeline left last is being saved.
  @ObservationIgnored var placeSaved: Task<Void, Never>?
  let mentions: MentionsTimelineModel
  let messages: MessagesModel
  let search: SearchModel
  /// The account's own profile (decision 0002, "Profiles").
  let profile: ProfileTimelineModel
  let settings: SettingsModel
  /// Who did something with a post, for the menus of its row.
  let people: PostPeople
  /// The runs of Home's timeline started (`runHome()`). Only tests read it.
  @ObservationIgnored private(set) var homeRuns = 0
  @ObservationIgnored let session: AccountSession
  /// The pushed screens' models and their runs, by route.
  @ObservationIgnored private(set) var pushed: [Int: PushedScreen] = [:]
  @ObservationIgnored private var pushedRuns: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var routes = 0
  /// Counts `runPushed()` calls; `nil` while none runs.
  @ObservationIgnored private var pushedRun: Int?
  @ObservationIgnored private var pushedRunsStarted = 0
  /// The account is being left: Home's place was taken for the last time.
  @ObservationIgnored private var isLeft = false

  init(session: AccountSession) {
    self.session = session
    session.homeFirst.begin()
    timelines = session.makeTimelines()
    home = HomeTimelineModel(session: session, timeline: timelines.shown)
    mentions = MentionsTimelineModel(session: session)
    messages = MessagesModel(session: session)
    search = SearchModel(session: session)
    profile = ProfileTimelineModel(session: session, author: session.account)
    settings = SettingsModel(session: session)
    people = PostPeople(session: session)
    search.open = { [weak self] in self?.open($0) }
    profile.openPage = { [weak self] in self?.open($0, of: session.account, on: .profile) }
    timelines.changed = { [weak self] in self?.showChosenTimeline() }
    session.writer.openList = { [weak self] in self?.open($0, of: $1) }
  }

  /// A tap on `tab`. On the one that is shown, its list goes to its top or back (`TabTaps`); a screen pushed on it is left,
  /// which iOS does itself.
  func tapped(_ tab: Tab) {
    if tab == selection, self[keyPath: Self.path(of: tab)].isEmpty { taps[tab]?.list?.tabTapped() }
    selection = tab
  }

  /// What starts a new run of Home's timeline: a home sync started (a restart with new settings starts another).
  var homeRunKey: Int { session.homeStarts }

  struct MessagesRun: Hashable {
    let homeStarts: Int
    let keyChanges: Int
  }

  /// What starts a new run of the messages: a home sync started, or the key they need came or went.
  var messagesRunKey: MessagesRun {
    MessagesRun(homeStarts: session.homeStarts, keyChanges: session.writer.keyChanges)
  }

  /// Runs Home's timeline for the home sync running now, until the task is cancelled (the view runs it for each
  /// `homeRunKey`).
  func runHome() async {
    guard session.homeStarts > 0 else { return }
    homeRuns += 1
    await runShownTimeline()
    // Without a list: the store could not be opened, or the sync ended.
    if !Task.isCancelled { session.homeFirst.end() }
  }

  /// A home sync runs, and Home, which comes first, has opened.
  private func homeOpened() async -> Bool {
    guard session.homeStarts > 0 else { return false }
    return await session.homeFirst.wait()
  }

  /// Runs the account's profile for the sync running now, until the task is cancelled (with Home's run: a restart
  /// with new settings builds it again).
  func runProfile() async {
    guard await homeOpened() else { return }
    await profile.run()
  }

  /// Runs Mentions with Home's run, also while another tab is shown: its badge counts.
  func runMentions() async {
    guard await homeOpened() else { return }
    await mentions.run()
  }

  /// Runs the messages beside Home's run (`messagesRunKey`), also while another tab is shown: their badge counts.
  func runMessages() async {
    guard await homeOpened() else { return }
    await messages.run()
  }

  func runSearch() async {
    guard await homeOpened() else { return }
    await search.run()
  }

  /// Hands every change of the account's mutes to what is open, until the task is cancelled.
  func runMutes() async {
    for await rules in session.mutes.updates() {
      home.setMutes(rules)
      mentions.setMutes(rules)
      await messages.refresh()
      search.setMutes(rules)
      profile.setMutes(rules)
      people.model?.setMutes(rules)
      for screen in pushed.values { screen.setMutes(rules) }
    }
  }

  // MARK: Leaving the account

  /// Saves Home's place for the last time, while its list is still there: the account opens at it again.
  func savePlace() async {
    isLeft = true
    await placeSaved?.value
    await home.savePositionNow()
  }

  /// Returns once what the taps do is stored, nothing works with the messages any more and the sync has stopped.
  func leave() async {
    await session.writer.finishTaps()
    for case .conversation(let conversation) in pushed.values { await conversation.keepDraft() }
    // Before the sync: a question it cuts off would read as people nobody could reach.
    await messages.close(isLeft: true)
    await session.stop()
    home.source?.stop()
  }

  /// Home left the screen. With its account it saves nothing any more: that save is not waited for, and could come after
  /// the account opened again.
  func homeDisappeared() {
    session.homeFirst.end()
    if isLeft { home.source?.stop() } else { home.disappeared() }
  }

  // MARK: Pushed screens

  /// Pushes `author`'s profile on `tab`'s stack, with a model of its own (another push of the same author gets another).
  func open(_ author: PublicKey, on tab: Tab) {
    let model = ProfileTimelineModel(session: session, author: author)
    model.openPage = { [weak self] in self?.open($0, of: author, on: tab) }
    push(.profile(author), .profile(model), on: tab)
  }

  /// Pushes a list that the profile of `author` opens. A second tap before the screen came does nothing.
  private func open(_ page: ProfilePage, of author: PublicKey, on tab: Tab) {
    let target = PushedRoute.Target.page(page, of: author)
    guard top(of: tab) != target else { return }
    switch page {
    case .pins: push(target, .pins(PinnedPostsModel(session: session, author: author)), on: tab)
    case .followed: push(target, .followed(FollowedPeople(of: author, writer: session.writer)), on: tab)
    case .collected(let collection):
      push(target, .collected(CollectedPostsModel(session: session, collection: collection)), on: tab)
    case .search(let name):
      push(target, .search(SearchModel(session: session, in: SearchedList(postsOf: author, named: name))), on: tab)
    }
  }

  /// Pushes `post`'s detail on `tab`'s stack, with a model of its own. A second tap before the screen came does nothing.
  /// `hints`: where the address that named it says it is.
  func open(post: PostName, hints: NoteHints? = nil, on tab: Tab) {
    guard top(of: tab) != .post(post) else { return }
    push(.post(post), .post(PostDetailModel(session: session, post: post, hints: hints)), on: tab)
  }

  func open(post: EventID, on tab: Tab) { open(post: .id(post), on: tab) }

  /// Pushes the posts that quote `post`. A second tap before the screen came does nothing.
  func open(quotesOf post: EventID, on tab: Tab) {
    guard top(of: tab) != .quotes(post) else { return }
    push(.quotes(post), .quotes(PostQuotesModel(session: session, post: post)), on: tab)
  }

  /// Pushes a conversation on `tab`'s stack. A second tap before the screen came does nothing.
  func open(_ conversation: Conversation, on tab: Tab) {
    guard top(of: tab) != .conversation(conversation) else { return }
    push(
      .conversation(conversation), .conversation(ConversationModel(conversation, messages: messages)), on: tab)
  }

  func openMessageRequests() { push(.messageRequests, .messageRequests(messages), on: .messages) }

  /// Where the account takes messages: the same editor as in Settings.
  func openMessageRelays() { push(.messageRelays, .messageRelays(settings.messageRelays), on: .messages) }

  /// Pushes the relay diagnostics over Home. A second tap before the screen came does nothing.
  func openDiagnostics() {
    guard top(of: .home) != .diagnostics else { return }
    push(.diagnostics, .diagnostics, on: .home)
  }

  /// Pushes who has no relay, over the diagnostics.
  func open(_ people: UnroutedPeople) {
    guard top(of: .home) != .unrouted(people) else { return }
    push(.unrouted(people), .unrouted(people), on: .home)
  }

  /// Pushes a hashtag's list on `tab`'s stack. A tap on the hashtag whose list is shown does nothing.
  func open(hashtag: String, on tab: Tab) {
    guard top(of: tab) != .hashtag(hashtag) else { return }
    let model = ProfileTimelineModel(session: session, subject: .hashtag(hashtag))
    push(.hashtag(hashtag), .hashtag(model, hashtag), on: tab)
  }

  /// What the search field names opens on the Search tab.
  private func open(_ target: SearchModel.Target) {
    switch target {
    case .profile(let author): if top(of: .search) != .profile(author) { open(author, on: .search) }
    case .post(let post, let hints): open(post: post, hints: hints, on: .search)
    case .hashtag(let hashtag): open(hashtag: hashtag, on: .search)
    }
  }

  private func top(of tab: Tab) -> PushedRoute.Target? { self[keyPath: Self.path(of: tab)].last?.target }

  func push(_ target: PushedRoute.Target, _ screen: PushedScreen, on tab: Tab) {
    routes += 1
    let route = PushedRoute(target: target, number: routes)
    pushed[route.number] = screen
    if pushedRun != nil { startRun(route.number) }
    self[keyPath: Self.path(of: tab)].append(route)
  }

  private static func path(of tab: Tab) -> ReferenceWritableKeyPath<AccountTabsModel, [PushedRoute]> {
    switch tab {
    case .home: \.homePath
    case .mentions: \.mentionsPath
    case .messages: \.messagesPath
    case .search: \.searchPath
    case .profile: \.profilePath
    }
  }

  /// The model of a pushed screen while its route is on a stack.
  func screen(for route: PushedRoute) -> PushedScreen? { pushed[route.number] }

  /// Runs the pushed screens on the sync running now until the task is cancelled (with Home's run: a restart with
  /// new settings runs each again on the new sync); one pushed meanwhile starts at once.
  func runPushed() async {
    guard session.homeStarts > 0 else { return }
    pushedRunsStarted += 1
    let run = pushedRunsStarted
    pushedRun = run
    for number in pushed.keys.sorted() { startRun(number) }
    // Waits until the task is cancelled: a stream's iteration ends then.
    let (wait, _) = AsyncStream.makeStream(of: Never.self)
    for await _ in wait {}
    // A newer run may have started before this one saw its cancellation: its runs stay.
    guard pushedRun == run else { return }
    pushedRun = nil
    for task in pushedRuns.values { task.cancel() }
    pushedRuns = [:]
  }

  /// The runs pushed screens started. Only tests read it.
  var pushedRunCount: Int { pushedRuns.count }

  private func startRun(_ number: Int) {
    guard let screen = pushed[number] else { return }
    pushedRuns.removeValue(forKey: number)?.cancel()
    pushedRuns[number] = Task { await screen.run() }
  }

  /// A route popped off its stack ends its model and its run.
  private func dropPopped() {
    let shown = Set((homePath + mentionsPath + messagesPath + searchPath + profilePath).map(\.number))
    for number in pushed.keys.sorted() where !shown.contains(number) {
      pushed[number] = nil
      pushedRuns.removeValue(forKey: number)?.cancel()
    }
  }
}
