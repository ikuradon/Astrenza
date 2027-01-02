import DebugTimelineWorld
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

extension AccountTabsModel {
  /// The model of a pushed profile.
  func model(for route: PushedRoute) -> ProfileTimelineModel? {
    if case .profile(let model) = screen(for: route) { return model }
    return nil
  }
}

/// The account's tabs (`AccountTabsModel`): another tab and back keeps Home's model, its run and its source, and only a
/// new home sync starts another run.
@MainActor @Suite(.hangCap)
struct AccountTabsModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "tabs-alice")

  /// A session whose home sync started, with the tabs over it.
  private func tabs() async throws -> (AccountTabsModel, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (AccountTabsModel(session: session), sync)
  }

  @Test func homeIsTheTabShownFirst() async throws {
    let (tabs, _) = try await tabs()
    #expect(tabs.selection == .home)
  }

  /// The view runs Home for each `homeRunKey` and calls `disappeared()` and `appeared()` as the tabs change.
  @Test func switchingTabsKeepsHomesModelRunAndSource() async throws {
    let (tabs, sync) = try await tabs()
    let home = tabs.home
    let settings = tabs.settings
    let key = tabs.homeRunKey
    tabs.home.appeared()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    await eventually { tabs.home.source != nil }
    let source = try #require(tabs.home.source)
    for _ in 0..<3 {
      tabs.selection = .search
      tabs.home.disappeared()
      #expect(tabs.homeRunKey == key)
      tabs.selection = .home
      tabs.home.appeared()
    }
    #expect(tabs.home === home)
    #expect(tabs.settings === settings)
    #expect(tabs.homeRunKey == key)
    #expect(tabs.homeRuns == 1)
    #expect(tabs.home.source === source)
    #expect(backend.syncs.count == 1)
    #expect(await sync.count("startHome") == 1)
  }

  /// Saving settings that restart the sync starts a new home sync: the key changes once and the same Home model runs
  /// again.
  @Test func aRestartWithNewSettingsRunsTheSameHomeAgain() async throws {
    let (tabs, _) = try await tabs()
    let session = tabs.session
    let home = tabs.home
    let key = tabs.homeRunKey
    var settings = session.settings
    settings.outboxBudget = 12
    tabs.selection = .search
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    await second.setAuthors([alice.publicKey])
    await second.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    #expect(tabs.homeRunKey != key)
    #expect(tabs.home === home)
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    await eventually { tabs.home.source != nil }
    #expect(tabs.homeRuns == 1)
  }

  /// A hashtag's list opens on the tab it was tapped on, with a model of its own; the hashtag of the list shown opens
  /// nothing more.
  @Test func aHashtagOpensItsListOnTheSameTab() async throws {
    let (tabs, _) = try await tabs()
    tabs.open(hashtag: "nostr", on: .mentions)
    tabs.open(hashtag: "nostr", on: .mentions)
    let route = try #require(tabs.mentionsPath.last)
    #expect(tabs.mentionsPath.map(\.target) == [.hashtag("nostr")])
    guard case .hashtag(let model, "nostr") = tabs.screen(for: route) else {
      Issue.record("no list for the hashtag")
      return
    }
    #expect(model.subject == .hashtag("nostr"))
    tabs.open(hashtag: "bitcoin", on: .mentions)
    #expect(tabs.mentionsPath.count == 2 && tabs.homePath.isEmpty)
  }

  /// What the menus of a post open: its quotes on the tab shown, once, and who reacted in a sheet.
  @Test func theListsOfAPostOpenOnTheTabShown() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "a post")
    backend.timelineStore = RecordingStore([post])
    let (tabs, _) = try await tabs()
    tabs.selection = .search
    let writer = tabs.session.writer
    let open = try #require(writer.openList)
    open(.quotes, post.id)
    open(.quotes, post.id)
    #expect(tabs.searchPath.map(\.target) == [.quotes(post.id)] && tabs.homePath.isEmpty)
    open(.reactions, post.id)
    await eventually { writer.reacting != nil }
    #expect(writer.reacting?.start == .reactions && writer.reacting?.source === tabs.people.model?.source)
    tabs.people.closed()
    #expect(tabs.people.model == nil)
  }

  /// What somebody wrote around a moment, on the tab shown and once; the sheet it is chosen in closes. Another moment of
  /// theirs is another screen.
  @Test func thePostsAroundAMomentOpenOnTheTabShown() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "a post")
    backend.timelineStore = RecordingStore([post])
    let (tabs, _) = try await tabs()
    let run = Task { await tabs.runPushed() }
    defer { run.cancel() }
    tabs.selection = .mentions
    let writer = tabs.session.writer
    writer.openList?(.reactions, post.id)
    await eventually { writer.reacting != nil }
    let (first, second) = try (
      #require(PersonMoment(alice.publicKey, nil, at: 200)), #require(PersonMoment(alice.publicKey, nil, at: 300))
    )
    for moment in [first, first, second] { writer.around?.posts(moment) }
    #expect(tabs.mentionsPath.map(\.target) == [.around(alice.publicKey, 200), .around(alice.publicKey, 300)])
    #expect(writer.reacting == nil && tabs.homePath.isEmpty)
    guard case .around(let model) = tabs.screen(for: try #require(tabs.mentionsPath.first)) else {
      Issue.record("no list")
      return
    }
    await eventually { model.source != nil }
    #expect(model.moment == 200 && model.source?.heldPosts == [post.id])
    tabs.mentionsPath = []
    #expect(tabs.pushedRunCount == 0)
  }

  /// What the search field names opens on the Search tab.
  @Test func theSearchFieldOpensOnItsOwnTab() async throws {
    let (tabs, _) = try await tabs()
    tabs.search.text = try NIP19Entity.npub(alice.publicKey).bech32()
    #expect(tabs.searchPath.map(\.target) == [.profile(alice.publicKey)])
    tabs.search.submit()
    #expect(tabs.searchPath.count == 1, "the search key opened the same profile again")
    tabs.search.text = "#Nostr"
    tabs.search.submit()
    #expect(tabs.searchPath.last?.target == .hashtag("nostr"))
    #expect(tabs.homePath.isEmpty)
  }

  // MARK: Pushed profiles

  /// A pushed profile's model and run live with the tabs: another tab and back, or a profile pushed over it and popped,
  /// keeps its lists and fetches nothing again.
  @Test func aPushedProfileKeepsItsListsThroughATabSwitchAndAPushOverIt() async throws {
    let (tabs, sync) = try await tabs()
    let bob = TestSigner(label: "tabs-bob")
    let run = Task { await tabs.runPushed() }
    defer { run.cancel() }
    tabs.open(alice.publicKey, on: .home)
    let route = try #require(tabs.homePath.last)
    let model = try #require(tabs.model(for: route))
    model.appeared()
    await eventually { model.shown != nil && model.endsHandled == 1 && !model.newestRunning }
    let source = try #require(model.shown)
    for _ in 0..<3 {
      tabs.selection = .search
      model.disappeared()
      tabs.selection = .home
      model.appeared()
    }
    tabs.open(bob.publicKey, on: .home)
    model.disappeared()
    let over = try #require(tabs.homePath.last)
    #expect(tabs.model(for: over)?.author == bob.publicKey)
    tabs.homePath.removeLast()
    model.appeared()
    #expect(tabs.model(for: over) == nil, "a popped profile kept its model")
    #expect(tabs.model(for: route) === model)
    #expect(model.shown === source)
    #expect(model.endsHandled == 1)
    #expect(await sync.postQueries.filter { $0.authors == [alice.publicKey] }.count == 1)
  }

  /// The same author pushed twice is two screens, each with its model.
  @Test func eachPushHasItsOwnModel() async throws {
    let (tabs, _) = try await tabs()
    tabs.open(alice.publicKey, on: .home)
    tabs.open(alice.publicKey, on: .home)
    tabs.open(alice.publicKey, on: .profile)
    let routes = tabs.homePath + tabs.profilePath
    #expect(Set(routes).count == 3)
    let models = routes.compactMap { tabs.model(for: $0) }
    #expect(models.count == 3)
    #expect(Set(models.map(ObjectIdentifier.init)).count == 3)
    tabs.homePath = []
    #expect(tabs.model(for: routes[0]) == nil && tabs.model(for: routes[1]) == nil)
    #expect(tabs.model(for: routes[2]) != nil)
  }

  /// A sync restarted with new settings while a profile is pushed runs the same pushed model again, on the new sync.
  @Test func aRestartRunsThePushedProfilesOnTheNewSync() async throws {
    let (tabs, first) = try await tabs()
    let session = tabs.session
    var run = Task { await tabs.runPushed() }
    tabs.open(alice.publicKey, on: .home)
    let route = try #require(tabs.homePath.last)
    let model = try #require(tabs.model(for: route))
    await eventually { model.shown != nil && model.endsHandled == 1 && !model.newestRunning }
    let before = model.shown
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(second !== first)
    await second.setAuthors([alice.publicKey])
    await second.finishDiscovery()
    await eventually { session.homeStarts == 2 }
    // The view's task for the new key: the old one is cancelled, a new one starts.
    run.cancel()
    run = Task { await tabs.runPushed() }
    defer { run.cancel() }
    await eventually { await second.postQueries.count == 1 }
    await eventually { model.shown != nil && model.shown !== before && !model.newestRunning }
    #expect(tabs.model(for: route) === model)
    #expect(await second.postQueries.map(\.authors) == [[alice.publicKey]])
    #expect(await first.postQueries.count == 1)
    #expect(tabs.pushedRunCount == 1)
  }
}

extension AccountTabsModelTests {
  /// On the tab that is shown, and only there: with a screen pushed over the list, the tap leads back to the list.
  @Test func aTapOnTheShownTabIsForItsList() async throws {
    final class List: ListOfTab {
      var taps = 0
      func tabTapped() { taps += 1 }
    }
    let (tabs, _) = try await tabs()
    let list = List()
    tabs.taps[.mentions]?.list = list
    tabs.tapped(.mentions)
    #expect(tabs.selection == .mentions && list.taps == 0)
    tabs.tapped(.mentions)
    #expect(list.taps == 1)
    tabs.open(alice.publicKey, on: .mentions)
    tabs.tapped(.mentions)
    #expect(list.taps == 1)
  }

  /// A background result with other follows, then one with other routes only, starts no home sync: Home rebuilds in
  /// place for the follows, and the Profile tab and a pushed profile (one author each, not the follows) keep their runs
  /// and lists and fetch nothing again.
  @Test func aSwapKeepsTheProfilesRunsAndLists() async throws {
    let (tabs, sync) = try await tabs()
    let session = tabs.session
    let key = tabs.homeRunKey
    session.homeFirst.end()
    let pushedRun = Task { await tabs.runPushed() }
    let profileRun = Task { await tabs.runProfile() }
    defer {
      pushedRun.cancel()
      profileRun.cancel()
    }
    tabs.open(alice.publicKey, on: .home)
    let route = try #require(tabs.homePath.last)
    let model = try #require(tabs.model(for: route))
    let own = tabs.profile
    await eventually { model.shown != nil && model.endsHandled == 1 && !model.newestRunning }
    await eventually { own.shown != nil && own.endsHandled == 1 && !own.newestRunning }
    let pushedShown = try #require(model.shown)
    let ownShown = try #require(own.shown)
    await sync.publish {
      $0.discovery.changes = 1
      $0.discovery.followsChanges = 1
    }
    await eventually { session.followsSwaps == 1 }
    await sync.publish { $0.discovery.changes = 2 }
    await sync.statesSettled()
    #expect(tabs.homeRunKey == key, "a swap started a new run of the tabs")
    #expect(model.shown === pushedShown && own.shown === ownShown, "a swap built a profile's lists again")
    #expect(model.endsHandled == 1 && own.endsHandled == 1)
    #expect(await sync.postQueries.count == 2)
    #expect(await sync.count("startHome") == 1)
    #expect(tabs.pushedRunCount == 1)
  }

  /// A mute dims what every open screen shows of the person, and later rules take it back.
  @Test func aMuteReachesEveryOpenScreen() async throws {
    let question = TestSigner(label: "tabs-bob").sign(createdAt: 50, kind: 1, content: "his")
    let tags: [NostrKit.Tag] = [["e", question.id.hex, "", "root"], ["p", FixtureData.account.hex]]
    let note = alice.sign(createdAt: 100, kind: 1, tags: tags, content: "hers")
    backend.marks.saveMentionMarks(MentionMarks(seen: .above(second: 0)), of: FixtureData.account)
    backend.timelineStore = RecordingStore([question, note])
    let (tabs, _) = try await tabs()
    let runs = [
      Task { await tabs.runHome() }, Task { await tabs.runMentions() }, Task { await tabs.runPushed() },
      Task { await tabs.runMutes() },
    ]
    defer { for run in runs { run.cancel() } }
    tabs.open(alice.publicKey, on: .home)
    let profile = try #require(tabs.homePath.last.flatMap(tabs.model(for:)))
    // Not hers: a post opened by name always shows.
    tabs.open(post: question.id, on: .home)
    guard case .post(let detail) = try #require(tabs.homePath.last.flatMap(tabs.screen(for:))) else {
      Issue.record("no detail was pushed")
      return
    }
    func mutes() -> [HomeMute?] {
      let lists = [tabs.home.source, tabs.mentions.source, profile.replies]
      // A row dims once a frame drew it.
      for list in lists { list?.tick(now: 3) }
      return lists.map { $0?.materializer.post(note.id)?.mute } + [detail.source.post(note.id)?.mute]
    }
    await eventually { mutes() == Array(repeating: HomeMute.none, count: 4) }
    let model = tabs.session.mutes
    try model.mute(.person, alice.publicKey.hex, for: .day)
    await eventually { mutes() == Array(repeating: HomeMute.dimmed, count: 4) }
    for item in model.items { model.remove(item) }
    await eventually { mutes() == Array(repeating: HomeMute.none, count: 4) }
  }
}
