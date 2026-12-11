import DebugTimelineWorld
import Testing

@testable import Astrenza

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
      tabs.selection = .settings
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
    tabs.selection = .settings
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
}
