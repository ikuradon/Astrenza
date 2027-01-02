import AstrenzaDesign
import SwiftUI

/// What covers the app while it opens (docs/spec.md, "The start"), so that nobody sees the screen being put together. It
/// begins as the system's launch screen looks, and gives way once Home stands, or at once when there is something else to
/// see or the user taps it. With a start screen (`LaunchPlan`) it stands for a moment on purpose; without one it is gone
/// as soon as it can. Its clock is the caller's.
struct LaunchCover: Equatable {
  /// Its times, from its first frame on; those of what a start shows are in `LaunchShows.swift`.
  enum Times {
    /// When the planet comes where there is no start screen: a quick start shows nothing.
    static let planet = Duration.milliseconds(800)
    /// When it says what it waits for.
    static let words = Duration.seconds(LaunchTimes.words)
    /// When it goes, whatever is missing.
    static let longest = Duration.seconds(LaunchTimes.longest)
    /// How long that planet stays at least once it came, or it would only flash.
    static let planetStays = Duration.milliseconds(300)
    /// How long Home's posts wait at most for the account's own likes and picture and the numbers on the tabs.
    static let settling = Duration.milliseconds(300)
  }

  enum Look: Equatable {
    /// The plain background, or what the start screen shows.
    case plain
    /// Without a start screen only: that one has its own.
    case planet
    case words
    /// It gives way, and holds no tap back any more.
    case going(Way)
    case gone
  }

  enum Way: Equatable {
    /// With an opening, or as the joke ends.
    case opening
    case tapped
    /// Something else is to be seen.
    case fading
  }

  /// What the app under it is doing.
  enum Under: Equatable {
    /// Home's posts are on their way.
    case opening
    /// They are drawn, or Home has none. `isSettled`: so is what stands around them.
    case opened(isSettled: Bool)
    /// Something to see at once: a sign-in, a question, a problem, or another page than Home.
    case wanted
  }

  private(set) var look = Look.plain
  /// How long the start screen stands at least; nil: there is none.
  let stands: Duration?
  /// How long the start screen takes to go.
  private let leaves: Duration
  private var planetCame: Duration?
  private var opened: Duration?
  private var end: Duration?

  init(stands: Duration? = nil, leaves: Duration = .seconds(LaunchTimes.fade)) {
    (self.stands, self.leaves) = (stands, leaves)
  }

  /// Looks at what is under it now. Returns when it changes by itself; nil: not before something under it does.
  mutating func update(over under: Under, at now: Duration) -> Duration? {
    if case .going(let way) = look, let end {
      guard way == .opening, under == .wanted else {
        if now >= end { look = .gone }
        return look == .gone ? nil : end
      }
    }
    guard look != .gone else { return nil }
    if under == .wanted { return go(.fading, at: now) }
    let due = due(over: under, at: now)
    guard now < due else { return go(.opening, at: now) }
    if stands == nil, under == .opening, now >= Times.planet {
      look = .planet
      planetCame = planetCame ?? now
    }
    guard under == .opening else { return due }
    if now >= Times.words { look = .words }
    return [stands == nil ? Times.planet : Times.words, Times.words].first { $0 > now } ?? due
  }

  /// The user has seen enough. Returns when it is gone.
  mutating func tap(at now: Duration) -> Duration? {
    switch look {
    case .going, .gone: end
    case .plain, .planet, .words: go(.tapped, at: now)
    }
  }

  /// Nobody looks at it any more.
  mutating func drop() { look = .gone }

  private mutating func go(_ way: Way, at now: Duration) -> Duration? {
    look = .going(way)
    let seconds =
      switch way {
      case .opening: leaves
      case .tapped: Duration.seconds(LaunchTimes.tapped)
      case .fading: Duration.seconds(LaunchTimes.fade)
      }
    end = now + seconds
    return end
  }

  private mutating func due(over under: Under, at now: Duration) -> Duration {
    guard case .opened(let isSettled) = under else { return Times.longest }
    let opened = opened ?? now
    self.opened = opened
    let settled = isSettled ? now : opened + Times.settling
    let seen = planetCame.map { $0 + Times.planetStays } ?? .zero
    return min(max(settled, seen, stands ?? .zero), Times.longest)
  }
}

extension LaunchCover.Under {
  @MainActor init(_ app: AppModel?) {
    guard let app else {
      self = .opening
      return
    }
    guard let tabs = app.tabs, app.problem == nil, app.removing == nil, !app.isAdding, tabs.hasNothingToSay else {
      self = .wanted
      return
    }
    self = tabs.session.homeFirst.isOver ? .opened(isSettled: app.isSettled(around: tabs)) : .opening
  }
}

extension AccountTabsModel {
  /// Home is shown, and it neither asks nor explains anything: no question of a relay or the signer, no problem, no
  /// look for the people it needs first.
  fileprivate var hasNothingToSay: Bool {
    if case .running = session.state.discovery.phase { return false }
    return selection == .home && homePath.isEmpty && !isShowingSettings
      && session.relayQuestion == nil && session.writer.remote.page == nil
      && session.syncProblem == nil && home.problem == nil && !home.looksForPeople
  }
}

extension AppModel {
  /// The account's picture and the numbers on the tabs are there, and the posts' buttons say what it did.
  fileprivate func isSettled(around tabs: AccountTabsModel) -> Bool {
    let account = tabs.session.account
    let picture = accounts.first { $0.account == account }?.picture
    let hasPicture = picture.map { pictures.loaded[$0] != nil } ?? (pictures.planets[account] != nil)
    let (mentions, messages) = (tabs.mentions, tabs.messages)
    return hasPicture && tabs.session.ownActivity.isRead && (mentions.source != nil || mentions.problem != nil)
      && (messages.isLoaded || messages.problem != nil || !tabs.session.writer.canWrite)
  }
}

extension View {
  /// Covers the app while it opens; `app` is nil before its model is made.
  func coveredAtLaunch(_ app: AppModel?) -> some View { modifier(CoveredAtLaunch(app: app)) }
}

struct CoveredAtLaunch: ViewModifier {
  let app: AppModel?
  @State var launch = LaunchRun()
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    let look = launch.cover.look
    // That the cover has gone is not something else to be seen: Home's posts may still be on their way.
    let isDone = look == .gone && !launch.isWatching
    let under: LaunchCover.Under = isDone ? .wanted : LaunchCover.Under(app)
    content
      .overlay {
        if look != .gone {
          LaunchCoverView(launch: launch)
            // It has faded by itself then. Not a transition of SwiftUI's: on a busy phone that did not end, and the next
            // change on Home brought the cover back, for good.
            .transition(.identity)
        }
      }
      .task(id: under) { await launch.follow(under) }
      .onChange(of: launch.homeStood(app?.tabs?.session.homeFirst)) { _, stood in
        if let stood { launch.homeStands(at: stood) }
      }
      .onChange(of: scenePhase) { _, phase in
        switch phase {
        case .active: launch.appIsUsed()
        case .background: launch.appWasLeft()
        default: break
        }
      }
  }
}

/// The start itself, over whatever it gives way to.
struct LaunchCoverView: View {
  let launch: LaunchRun

  var body: some View {
    let look = launch.cover.look
    ZStack {
      if let plan = launch.plan {
        LaunchScreen(plan: plan, launch: launch, look: look, stood: launch.stood).ignoresSafeArea()
      } else {
        PlainCover(look: look)
      }
    }
    .allowsHitTesting(!look.isGoing)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(look.isGoing ? [] : .isModal)
    .accessibilityHidden(look.isGoing)
    .accessibilityIdentifier("launch.cover")
  }
}

/// Without a start screen: the plain background, and the planet and a line when it takes long.
private struct PlainCover: View {
  let look: LaunchCover.Look

  var body: some View {
    // The planet stands in the middle from the start, and the words come below it.
    VStack(spacing: 28) {
      Color.clear
      ZStack {
        if look == .planet || look == .words { LoadingPlanet(size: .large) }
      }
      .frame(height: LoadingPlanet.Size.large.room.height)
      ZStack(alignment: .top) {
        Color.clear
        if look == .words {
          Text("Opening your posts")
            .font(.role(.banner))
            .foregroundStyle(.textSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // As the system's launch screen, so that nothing flashes.
    .background(Color(uiColor: .systemBackground))
    .opacity(look.isGoing ? 0 : 1)
    // Nothing under it takes a tap.
    .contentShape(.rect)
  }
}

extension LaunchCover.Look {
  fileprivate var isGoing: Bool {
    if case .going = self { true } else { false }
  }
}
