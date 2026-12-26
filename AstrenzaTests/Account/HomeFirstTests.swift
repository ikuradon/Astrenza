import DebugTimelineWorld
import NostrKit
import Sync
import SyncCore
import Testing
import TimelineSources

@testable import Astrenza

/// Home comes first (docs/spec.md, "Home"): what its first posts do not need waits for them, and never for ever.
@MainActor @Suite(.hangCap)
struct HomeFirstTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "home-first-alice")

  /// How Home opens without a post on the screen.
  enum End: CaseIterable {
    case noPosts
    case storeNotOpened
    case leftForAnotherTab
    case appInTheBackground
    case peopleLookedFor
  }

  /// What waits: the account's own likes, the look for follows made elsewhere, Mentions, the messages, the search and
  /// the account's profile.
  private static let waiters = 6

  /// The account as the app opens it, with Home on the screen.
  private func opened() async throws -> (AccountTabsModel, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    let tabs = AccountTabsModel(session: session)
    tabs.home.appeared()
    await session.start(snapshot: true)
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.publish(AccountSessionLaunchTests.fromSnapshot)
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (tabs, sync)
  }

  /// As the view does for each home sync.
  private func run(_ tabs: AccountTabsModel) -> [Task<Void, Never>] {
    [
      Task { await tabs.runHome() }, Task { await tabs.runMentions() }, Task { await tabs.runMessages() },
      Task { await tabs.runSearch() }, Task { await tabs.runProfile() },
    ]
  }

  @Test func theRestWaitsForHomesPosts() async throws {
    let post = alice.sign(createdAt: 1_000, kind: 1, content: "a synthetic post")
    backend.timelineStore = RecordingStore([post])
    let (tabs, sync) = try await opened()
    let homeFirst = tabs.session.homeFirst
    // Home reads the store, and waits for the sync's first state before it shows its list.
    await sync.setHoldNextStates(true)
    let runs = run(tabs)
    defer { for run in runs { run.cancel() } }
    await eventually { await sync.heldStates == 1 }
    await eventually { homeFirst.waiting.count == Self.waiters }
    #expect(await sync.storedSubscriberCount == 1, "another list than Home's reads the store")
    #expect(await sync.count("homeOpened") == 0)

    await sync.publish { _ in }
    await eventually { tabs.home.source != nil }
    let source = try #require(tabs.home.source)
    #expect(source.post(HomeTimelineSource.rowID(post.id)) != nil)
    #expect(!homeFirst.isOver, "Home's rows are there, but no list drew them")
    #expect(homeFirst.stood == nil)
    let list = TopInView()
    source.rowPlacement = list
    await eventually { homeFirst.isOver }
    #expect(homeFirst.stood != nil, "nobody knows how long the start took")
    withExtendedLifetime(list) {}
    await eventually { await sync.count("homeOpened") == 1 }
    await eventually { await sync.storedSubscriberCount > 1 }
    #expect(homeFirst.waiting.isEmpty)
  }

  @Test(arguments: End.allCases)
  func nothingWaitsForAHomeThatShowsNoPosts(_ end: End) async throws {
    backend.timelineStore = RecordingStore([])
    let (tabs, sync) = try await opened()
    let homeFirst = tabs.session.homeFirst
    switch end {
    case .noPosts: break
    case .storeNotOpened: backend.failTimelineStore = true
    case .leftForAnotherTab, .appInTheBackground: await sync.setHoldNextStates(true)
    case .peopleLookedFor:
      tabs.timelines.add(.own(.home(of: alice.publicKey)))
      tabs.showHome(try #require(tabs.timelines.listed.first))
      tabs.home.appeared()
    }
    let runs = run(tabs)
    defer { for run in runs { run.cancel() } }
    let list = TopInView()
    if end == .noPosts {
      await eventually { tabs.home.source != nil }
      tabs.home.source?.rowPlacement = list
    }
    if end == .leftForAnotherTab || end == .appInTheBackground {
      await eventually { homeFirst.waiting.count == Self.waiters }
      if end == .appInTheBackground { tabs.home.sceneChanged(background: true) } else { tabs.homeDisappeared() }
    }
    await eventually { homeFirst.isOver }
    await eventually { await sync.count("homeOpened") == 1 }
    #expect(homeFirst.stood == nil, "a start without posts has no length")
    if end != .noPosts { #expect(tabs.home.source == nil) }
    withExtendedLifetime(list) {}
  }

  /// The settings changed, or the account was left, before Home showed: the sync that went looks for nothing, and the
  /// new one does once.
  @Test func aRestartBeforeHomeShowsWaitsAnew() async throws {
    let (tabs, first) = try await opened()
    await first.setHoldNextStates(true)
    let runs = run(tabs)
    await eventually { await first.heldStates == 1 }
    await eventually { tabs.session.homeFirst.waiting.count == Self.waiters }
    var settings = tabs.session.settings
    settings.outboxBudget = 12
    try await tabs.session.apply(settings)
    for run in runs { run.cancel() }
    let second = try #require(backend.lastSync)
    await second.setAuthors([alice.publicKey])
    await second.publish(AccountSessionLaunchTests.fromSnapshot)
    await eventually { tabs.session.homeStarts == 2 }
    #expect(!tabs.session.homeFirst.isOver)
    let again = run(tabs)
    defer { for run in again { run.cancel() } }
    await eventually { tabs.home.source != nil }
    let list = TopInView()
    tabs.home.source?.rowPlacement = list
    await eventually { await second.count("homeOpened") == 1 }
    #expect(await first.count("homeOpened") == 0)
    withExtendedLifetime(list) {}
  }
}
