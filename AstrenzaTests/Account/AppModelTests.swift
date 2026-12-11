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
    guard case .entry = model.screen else {
      Issue.record("expected the entry screen")
      return
    }
    #expect(backend.syncs.isEmpty)
  }

  @Test func theRememberedAccountOpensAndStartsItsHomeSync() async throws {
    backend.currentAccount = FixtureData.account
    let model = AppModel(backend: backend)
    guard case .account(let session) = model.screen else {
      Issue.record("expected the account screen")
      return
    }
    #expect(session.account == FixtureData.account)
    await model.launch()
    await model.launch()
    let sync = try #require(backend.lastSync)
    #expect(backend.syncs.count == 1)
    #expect(await sync.calls == ["followLifecycle", "discover"])
    await sync.finishDiscovery()
    await eventually { await sync.count("startHome") == 1 }
  }

  @Test func aConfirmedEntryIsRememberedAndItsHomeSyncStarts() async throws {
    let model = AppModel(backend: backend)
    guard case .entry(let entry) = model.screen else {
      Issue.record("expected the entry screen")
      return
    }
    entry.text = "reader@example.com"
    await entry.lookUp()
    let sync = try #require(backend.lastSync)
    await sync.finishDiscovery()
    await eventually { if case .found = entry.status { true } else { false } }
    await entry.confirm()
    #expect(backend.currentAccount == FixtureData.account)
    guard case .account(let session) = model.screen else {
      Issue.record("expected the account screen")
      return
    }
    #expect(session.account == FixtureData.account)
    #expect(await sync.count("startHome") == 1)
    #expect(backend.syncs.count == 1)
  }

  @Test func usingAnotherAccountStopsTheSyncAndForgetsTheAccount() async throws {
    backend.currentAccount = FixtureData.account
    let model = AppModel(backend: backend)
    await model.launch()
    let sync = try #require(backend.lastSync)
    await model.useAnotherAccount()
    #expect(await sync.count("stop") == 1)
    #expect(backend.currentAccount == nil)
    guard case .entry = model.screen else {
      Issue.record("expected the entry screen")
      return
    }
  }
}
