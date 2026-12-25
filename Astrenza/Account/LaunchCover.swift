import SwiftUI

/// What covers the app while it opens (docs/spec.md, "Home"), so that nobody sees the screen being put together. It
/// begins as the system's launch screen looks, says more the longer it takes, and goes as soon as Home stands or there
/// is something else to see. Its clock is the caller's.
struct LaunchCover: Equatable {
  /// All of its times, from its first frame on. Guessed on a Mac: to be set on the phone.
  enum Times {
    /// When the planet comes: a quick start shows nothing.
    static let planet = Duration.milliseconds(800)
    /// When it says what it waits for.
    static let words = Duration.milliseconds(1_500)
    /// When it goes, whatever is missing.
    static let longest = Duration.seconds(3)
    /// How long the planet stays at least once it came, or it would only flash.
    static let planetStays = Duration.milliseconds(300)
    /// How long Home's posts wait at most for the account's own likes and picture and the numbers on the tabs.
    static let settling = Duration.milliseconds(300)
    /// How long it takes to fade, in seconds.
    static let fade = 0.2
  }

  enum Look: Comparable {
    case plain
    case planet
    case words
    case gone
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
  private var planetCame: Duration?
  private var opened: Duration?

  /// Looks at what is under it now. Returns when it changes by itself; nil: not before something under it does.
  mutating func update(over under: Under, at now: Duration) -> Duration? {
    guard look != .gone else { return nil }
    let end = end(over: under, at: now)
    guard now < end else {
      look = .gone
      return nil
    }
    guard under == .opening else { return end }
    if now >= Times.planet {
      look = now >= Times.words ? .words : .planet
      planetCame = planetCame ?? now
    }
    return [Times.planet, Times.words].first { $0 > now } ?? end
  }

  private mutating func end(over under: Under, at now: Duration) -> Duration {
    switch under {
    case .wanted: return now
    case .opening: return Times.longest
    case .opened(let isSettled):
      let opened = opened ?? now
      self.opened = opened
      let settled = isSettled ? now : opened + Times.settling
      let seen = planetCame.map { $0 + Times.planetStays } ?? .zero
      return min(max(settled, seen), Times.longest)
    }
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

private struct CoveredAtLaunch: ViewModifier {
  let app: AppModel?
  @State private var cover = LaunchCover()
  @State private var began = ContinuousClock.now

  func body(content: Content) -> some View {
    let under: LaunchCover.Under = cover.look == .gone ? .wanted : LaunchCover.Under(app)
    content
      .overlay {
        if cover.look != .gone { LaunchCoverView(look: cover.look).transition(.opacity) }
      }
      .task(id: under) {
        while !Task.isCancelled {
          var cover = cover
          let change = cover.update(over: under, at: .now - began)
          if cover != self.cover {
            withAnimation(.easeInOut(duration: LaunchCover.Times.fade)) { self.cover = cover }
          }
          guard let change else { return }
          try? await Task.sleep(until: began + change, clock: .continuous)
        }
      }
  }
}

private struct LaunchCoverView: View {
  let look: LaunchCover.Look

  var body: some View {
    // The planet stands in the middle from the start, and the words come below it.
    VStack(spacing: 28) {
      Color.clear
      ZStack {
        if look >= .planet { LoadingPlanet(size: .large) }
      }
      .frame(height: LoadingPlanet.Size.large.room.height)
      ZStack(alignment: .top) {
        Color.clear
        if look >= .words {
          Text("Opening your posts")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // As the system's launch screen, so that nothing flashes.
    .background(Color(uiColor: .systemBackground))
    // Nothing under it takes a tap.
    .contentShape(.rect)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityIdentifier("launch.cover")
  }
}
