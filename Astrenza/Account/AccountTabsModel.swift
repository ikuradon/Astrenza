import Compose
import HomeTimeline
import NostrKit
import Observation
import TimelineSources

/// A profile, a post's detail or a screen of the messages pushed on a tab's navigation stack, and the push's number (the same author or post
/// pushed twice is two screens, each with its model).
struct PushedRoute: Hashable {
  enum Target: Hashable {
    case profile(PublicKey)
    case post(EventID)
    case conversation(Conversation)
    case messageRequests
    case messageRelays
  }

  let target: Target
  let number: Int
}

/// The model of a pushed screen.
enum PushedScreen {
  case profile(ProfileTimelineModel)
  case post(PostDetailModel)
  case conversation(ConversationModel)
  /// Screens over what lives with the tabs: they run nothing of their own.
  case messageRequests(MessagesModel)
  case messageRelays(OwnRelaysModel)

  @MainActor func run() async {
    switch self {
    case .profile(let model): await model.run()
    case .post(let model): await model.run()
    case .conversation, .messageRequests, .messageRelays: break
    }
  }

  @MainActor func setMutes(_ rules: MuteRules) {
    switch self {
    case .profile(let model): model.setMutes(rules)
    case .post(let model): model.setMutes(rules)
    // The messages were read again without the people muted.
    case .conversation, .messageRequests, .messageRelays: break
    }
  }
}

/// The account's tabs, in a fixed order (Home, Mentions, Messages, Profile, Settings): the tab shown, each tab's pushed screens,
/// and their models, made once for the session and kept while the account is open, so another tab and
/// back keeps Home's timeline and the account's profile, their lists and their pending changes. The models of the
/// pushed profiles and posts live here too, as long as their route is on a stack: a screen pushed over one, or another tab, does
/// not end it. Every model runs once per home sync (`homeRunKey`), never because the tab shown changed.
@MainActor @Observable
final class AccountTabsModel {
  enum Tab: Hashable {
    case home
    case mentions
    case messages
    case profile
    case settings
  }

  var selection = Tab.home
  /// The profiles and posts pushed on each tab's navigation stack.
  var homePath: [PushedRoute] = [] { didSet { dropPopped() } }
  var mentionsPath: [PushedRoute] = [] { didSet { dropPopped() } }
  var messagesPath: [PushedRoute] = [] { didSet { dropPopped() } }
  var profilePath: [PushedRoute] = [] { didSet { dropPopped() } }
  let home: HomeTimelineModel
  let mentions: MentionsTimelineModel
  let messages: MessagesModel
  /// The account's own profile (decision 0002, "Profiles").
  let profile: ProfileTimelineModel
  let settings: SettingsModel
  /// The runs of Home's timeline started (`runHome()`). Only tests read it.
  @ObservationIgnored private(set) var homeRuns = 0
  @ObservationIgnored let session: AccountSession
  /// The pushed screens' models and their runs, by route.
  @ObservationIgnored private var pushed: [Int: PushedScreen] = [:]
  @ObservationIgnored private var pushedRuns: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var routes = 0
  /// Counts `runPushed()` calls; `nil` while none runs.
  @ObservationIgnored private var pushedRun: Int?
  @ObservationIgnored private var pushedRunsStarted = 0
  /// The account is being left: Home's place was taken for the last time.
  @ObservationIgnored private var isLeft = false

  init(session: AccountSession) {
    self.session = session
    home = HomeTimelineModel(session: session)
    mentions = MentionsTimelineModel(session: session)
    messages = MessagesModel(session: session)
    profile = ProfileTimelineModel(session: session, author: session.account)
    settings = SettingsModel(session: session)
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
    await home.run()
  }

  /// Runs the account's profile for the sync running now, until the task is cancelled (with Home's run: a restart
  /// with new settings builds it again).
  func runProfile() async {
    guard session.homeStarts > 0 else { return }
    await profile.run()
  }

  /// Runs Mentions with Home's run, also while another tab is shown: its badge counts.
  func runMentions() async {
    guard session.homeStarts > 0 else { return }
    await mentions.run()
  }

  /// Runs the messages beside Home's run (`messagesRunKey`), also while another tab is shown: their badge counts.
  func runMessages() async {
    guard session.homeStarts > 0 else { return }
    await messages.run()
  }

  /// Hands every change of the account's mutes to what is open, until the task is cancelled.
  func runMutes() async {
    for await rules in session.mutes.updates() {
      home.setMutes(rules)
      mentions.setMutes(rules)
      await messages.refresh()
      profile.setMutes(rules)
      for screen in pushed.values { screen.setMutes(rules) }
    }
  }

  // MARK: Leaving the account

  /// Saves Home's place for the last time, while its list is still there: the account opens at it again.
  func savePlace() async {
    isLeft = true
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
    if isLeft { home.source?.stop() } else { home.disappeared() }
  }

  // MARK: Pushed screens

  /// Pushes `author`'s profile on `tab`'s stack, with a model of its own (another push of the same author gets another).
  func open(_ author: PublicKey, on tab: Tab) {
    push(.profile(author), .profile(ProfileTimelineModel(session: session, author: author)), on: tab)
  }

  /// Pushes `post`'s detail on `tab`'s stack, with a model of its own. A second tap before the screen came does nothing.
  func open(post: EventID, on tab: Tab) {
    guard self[keyPath: Self.path(of: tab)].last?.target != .post(post) else { return }
    push(.post(post), .post(PostDetailModel(session: session, post: post)), on: tab)
  }

  /// Pushes a conversation on `tab`'s stack. A second tap before the screen came does nothing.
  func open(_ conversation: Conversation, on tab: Tab) {
    guard self[keyPath: Self.path(of: tab)].last?.target != .conversation(conversation) else { return }
    push(
      .conversation(conversation), .conversation(ConversationModel(conversation, messages: messages)), on: tab)
  }

  func openMessageRequests() { push(.messageRequests, .messageRequests(messages), on: .messages) }

  /// Where the account takes messages: the same editor as in Settings.
  func openMessageRelays() { push(.messageRelays, .messageRelays(settings.messageRelays), on: .messages) }

  private func push(_ target: PushedRoute.Target, _ screen: PushedScreen, on tab: Tab) {
    routes += 1
    let route = PushedRoute(target: target, number: routes)
    pushed[route.number] = screen
    if pushedRun != nil { startRun(route.number) }
    self[keyPath: Self.path(of: tab)].append(route)
  }

  /// Settings push nothing.
  private static func path(of tab: Tab) -> ReferenceWritableKeyPath<AccountTabsModel, [PushedRoute]> {
    switch tab {
    case .home, .settings: \.homePath
    case .mentions: \.mentionsPath
    case .messages: \.messagesPath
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
    let shown = Set((homePath + mentionsPath + messagesPath + profilePath).map(\.number))
    for number in pushed.keys.sorted() where !shown.contains(number) {
      pushed[number] = nil
      pushedRuns.removeValue(forKey: number)?.cancel()
    }
  }
}
