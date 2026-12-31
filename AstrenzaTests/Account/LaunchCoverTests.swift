import NostrKit
import RelayPool
import Sync
import SyncCore
import Testing

@testable import Astrenza

/// The cover over the app while it opens (docs/spec.md, "The start"). The times are given to it: nothing here waits.
@MainActor @Suite(.hangCap)
struct LaunchCoverTests {
  private typealias Times = LaunchCover.Times

  @Test func aQuickStartShowsNothingButThePlainBackground() {
    var cover = LaunchCover()
    #expect(cover.update(over: .opening, at: .zero) == Times.planet)
    expectToFade(&cover, over: .opened(isSettled: true), at: .milliseconds(700))
  }

  @Test func aSlowOneSaysMoreAndMoreAndGivesWayInTheEnd() {
    var cover = LaunchCover()
    #expect(cover.update(over: .opening, at: Times.planet) == Times.words)
    #expect(cover.look == .planet)
    #expect(cover.update(over: .opening, at: Times.words) == Times.longest)
    #expect(cover.look == .words)
    expectToFade(&cover, over: .opening, at: Times.longest)
  }

  @Test func aPlanetThatJustCameDoesNotFlash() {
    var cover = LaunchCover()
    _ = cover.update(over: .opening, at: Times.planet)
    let end = Times.planet + Times.planetStays
    #expect(cover.update(over: .opened(isSettled: true), at: Times.planet + .milliseconds(20)) == end)
    #expect(cover.look == .planet)
    expectToFade(&cover, over: .opened(isSettled: true), at: end)
  }

  @Test func thePostsWaitOnlyAMomentForWhatStandsAroundThem() {
    var cover = LaunchCover()
    let end = Duration.milliseconds(500) + Times.settling
    #expect(cover.update(over: .opened(isSettled: false), at: .milliseconds(500)) == end)
    #expect(cover.update(over: .opened(isSettled: false), at: .milliseconds(600)) == end)
    #expect(cover.look == .plain)
    expectToFade(&cover, over: .opened(isSettled: false), at: end)
  }

  @Test func whatWantsToBeSeenEndsItAtOnce() {
    var cover = LaunchCover()
    _ = cover.update(over: .opening, at: Times.planet)
    expectToFade(&cover, over: .wanted, at: Times.planet + .milliseconds(1))
    _ = cover.update(over: .opening, at: Times.words)
    #expect(cover.look == .gone, "it came back")
  }

  /// It holds no tap back from now on, and is taken away once nothing of it is to be seen.
  private func expectToFade(_ cover: inout LaunchCover, over under: LaunchCover.Under, at time: Duration) {
    let end = time + .milliseconds(200)
    #expect(cover.update(over: under, at: time) == end)
    #expect(cover.look == .going(under == .wanted ? .fading : .opening))
    #expect(cover.update(over: under, at: end) == nil)
    #expect(cover.look == .gone)
  }

  // MARK: - With a start screen

  /// Home is there long before: it stands for as long as it is meant to, and is gone a moment later.
  @Test func aStartScreenStandsItsTimeHoweverQuickHomeIs() {
    var cover = LaunchCover(stands: .milliseconds(800), leaves: .milliseconds(300))
    #expect(cover.update(over: .opening, at: .zero) == Times.words)
    #expect(cover.update(over: .opened(isSettled: true), at: .milliseconds(200)) == .milliseconds(800))
    #expect(cover.look == .plain)
    #expect(cover.update(over: .opened(isSettled: true), at: .milliseconds(800)) == .milliseconds(1_100))
    #expect(cover.look == .going(.opening))
    #expect(cover.update(over: .opened(isSettled: true), at: .milliseconds(1_100)) == nil)
    #expect(cover.look == .gone)
  }

  @Test func aStartScreenOverALateHomeSaysWhatItWaitsForAndOpensInTheEnd() {
    var cover = LaunchCover(stands: .milliseconds(800), leaves: .milliseconds(300))
    // It has a planet of its own.
    #expect(cover.update(over: .opening, at: .milliseconds(1_000)) == Times.words)
    #expect(cover.look == .plain)
    #expect(cover.update(over: .opening, at: Times.words) == Times.longest)
    #expect(cover.look == .words)
    _ = cover.update(over: .opening, at: Times.longest)
    #expect(cover.look == .going(.opening))
    // Home comes just then: that keeps nothing.
    #expect(cover.update(over: .opened(isSettled: true), at: Times.longest + .milliseconds(300)) == nil)
    #expect(cover.look == .gone)
  }

  @Test func aTapEndsAStartScreenAtOnce() {
    var cover = LaunchCover(stands: .milliseconds(1_500), leaves: .milliseconds(420))
    _ = cover.update(over: .opened(isSettled: true), at: .milliseconds(300))
    let end = cover.tap(at: .milliseconds(400))
    #expect(cover.look == .going(.tapped))
    #expect(end == .milliseconds(520))
    // Another one changes nothing.
    #expect(cover.tap(at: .milliseconds(450)) == end)
    #expect(cover.update(over: .opened(isSettled: true), at: .milliseconds(520)) == nil)
    #expect(cover.look == .gone)
  }

  /// A question comes while it stands, or while it already opens.
  @Test(arguments: [Duration.milliseconds(300), .milliseconds(850)])
  func aStartScreenGivesWayAtOnceToWhatIsToBeSeen(at time: Duration) {
    var cover = LaunchCover(stands: .milliseconds(800), leaves: .milliseconds(300))
    if time > .milliseconds(800) { _ = cover.update(over: .opened(isSettled: true), at: .milliseconds(800)) }
    let end = cover.update(over: .wanted, at: time)
    #expect(cover.look == .going(.fading))
    #expect(end == time + .milliseconds(200))
  }

  /// The hearts and repost marks of the first posts would change colour before the user's eyes.
  @Test func itWaitsForTheAccountsOwnLikes() async throws {
    let (backend, store) = (FakeBackend(), RecordingStore([]))
    backend.timelineStore = store
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    let tabs = try #require(app.tabs)
    let isOfOwnLikes: @Sendable (Filter) -> Bool = {
      $0.authors == [FixtureData.account] && $0.kinds?.contains(7) == true
    }
    store.setHolding(where: isOfOwnLikes)
    defer { store.setHolding(false) }
    await app.launch()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([FixtureData.key(7)])
    await sync.finishDiscovery()
    await eventually { tabs.session.homeStarts == 1 }
    await app.refreshAccounts()
    let runs = [Task { await tabs.runHome() }, Task { await tabs.runMentions() }]
    defer { for run in runs { run.cancel() } }
    tabs.session.homeFirst.end()
    await eventually {
      tabs.mentions.source != nil && app.pictures.planets[FixtureData.account] != nil
        && store.reads.contains { isOfOwnLikes($0.filter) }
    }
    #expect(LaunchCover.Under(app) == .opened(isSettled: false))
    store.setHolding(false)
    await eventually { LaunchCover.Under(app) == .opened(isSettled: true) }
  }

  /// What a launch meets that the cover may not hide.
  enum Wanted: CaseIterable {
    case signIn, problem, relayQuestion, discovery, peopleLookedFor, page, otherTab, settings
  }

  @Test(arguments: Wanted.allCases)
  func nothingThatNeedsTheUserIsCovered(_ wanted: Wanted) async throws {
    let backend = FakeBackend()
    if wanted != .signIn { backend.currentAccount = FixtureData.account }
    let app = AppModel(backend: backend)
    if wanted != .signIn {
      #expect(LaunchCover.Under(app) == .opening)
      let tabs = try #require(app.tabs)
      await app.launch()
      let sync = try #require(backend.lastSync)
      switch wanted {
      case .signIn: break
      case .problem: app.problem = .notOpened
      case .relayQuestion:
        await sync.publish {
          $0.authQuestions = [
            AuthQuestion(
              id: AuthQuestionID(value: 1), relay: FixtureData.relays[0], account: FixtureData.account)
          ]
        }
        await eventually { tabs.session.relayQuestion != nil }
      case .discovery:
        await sync.publish { $0.discovery.phase = .running(.account) }
        await eventually { tabs.session.state.discovery.phase == .running(.account) }
      case .peopleLookedFor: tabs.home.looksForPeople = true
      case .page: tabs.open(FixtureData.key(7), on: .home)
      case .otherTab: tabs.selection = .mentions
      case .settings: tabs.isShowingSettings = true
      }
    }
    #expect(LaunchCover.Under(app) == .wanted)
  }
}
