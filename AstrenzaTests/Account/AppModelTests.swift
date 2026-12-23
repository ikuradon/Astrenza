import NostrKit
import Sync
import Testing

@testable import Astrenza

@MainActor @Suite(.hangCap)
struct AppModelTests {
  let backend = FakeBackend()

  @Test func withoutAnAccountTheEntryScreenShows() async {
    let model = AppModel(backend: backend)
    await model.launch()
    #expect(model.tabs == nil)
    #expect(backend.syncs.isEmpty)
  }

  @Test func theRememberedAccountOpensAndStartsItsHomeSync() async throws {
    backend.currentAccount = FixtureData.account
    let model = AppModel(backend: backend)
    #expect(model.tabs?.session.account == FixtureData.account)
    await model.launch()
    await model.launch()
    let sync = try #require(backend.lastSync)
    #expect(backend.syncs.count == 1)
    #expect(await sync.calls == ["followLifecycle", "launch"])
    await sync.finishDiscovery()
    await eventually { await sync.count("startHome") == 1 }
  }

  @Test func aConfirmedEntryIsRememberedAndItsHomeSyncStarts() async throws {
    let model = AppModel(backend: backend)
    let entry = model.entry
    entry.text = "reader@example.com"
    await entry.lookUp()
    let sync = try #require(backend.lastSync)
    await sync.finishDiscovery()
    await eventually { if case .found = entry.status { true } else { false } }
    await entry.confirm()
    #expect(backend.currentAccount == FixtureData.account)
    #expect(model.tabs?.session.account == FixtureData.account)
    await eventually { await sync.count("startHome") == 1 }
    #expect(backend.syncs.count == 1)
  }

  /// Before there was a list of accounts, "Use another account" left none open.
  @Test func withoutARememberedAccountTheFirstOfTheListOpens() {
    backend.accounts = [FixtureData.key(7), FixtureData.account]
    #expect(AppModel(backend: backend).tabs?.session.account == FixtureData.key(7))
  }
}
