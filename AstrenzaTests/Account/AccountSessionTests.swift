import NostrKit
import RelayPool
import Sync
import Testing

@testable import Astrenza

@MainActor @Suite(.hangCap)
struct AccountSessionTests {
  let backend = FakeBackend()

  func started() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    return (session, sync)
  }

  @Test func startFollowsTheLifecycleAndRunsDiscovery() async throws {
    let (_, sync) = try await started()
    #expect(await sync.calls == ["followLifecycle", "discover"])
  }

  @Test func theHomeSyncWaitsForDiscovery() async throws {
    let (session, sync) = try await started()
    await session.startHome()
    #expect(await sync.count("startHome") == 0)
    await sync.finishDiscovery()
    await eventually { await sync.count("startHome") == 1 }
    await sync.publish { $0.notes = [] }
    await eventually { session.state.discovery.phase == .finished }
    #expect(await sync.count("startHome") == 1)
  }

  @Test func theHomeSyncStartsAtOnceAfterDiscovery() async throws {
    let (session, sync) = try await started()
    await sync.finishDiscovery()
    await eventually { session.state.discovery.phase == .finished }
    #expect(await sync.count("startHome") == 0)
    await session.startHome()
    #expect(await sync.count("startHome") == 1)
  }

  @Test func automaticMobileDataFollowsThePath() async throws {
    let (session, sync) = try await started()
    for path in [NetworkPathStatus.wifi, .cellular, .lowData, .wifi] { backend.send(path) }
    await eventually { await sync.mobileData.count == 4 }
    #expect(await sync.mobileData == [false, true, true, false])
    #expect(await sync.paths.map(\.available) == [true, true, true, true])
    #expect(session.mobileData(for: .cellular))
  }

  @Test func aChangedMobileDataModeAppliesWithoutARestart() async throws {
    let (session, sync) = try await started()
    backend.send(.wifi)
    await eventually { await sync.mobileData == [false] }
    var settings = session.settings
    settings.mobileDataMode = .on
    try await session.apply(settings)
    #expect(backend.syncs.count == 1)
    #expect(await sync.mobileData == [false, true])
    #expect(await sync.count("stop") == 0)
    #expect(backend.saved[FixtureData.account] == settings)
  }

  @Test func anyOtherChangeRestartsTheSync() async throws {
    let (session, first) = try await started()
    await session.startHome()
    await first.finishDiscovery()
    await eventually { await first.count("startHome") == 1 }
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    #expect(await first.count("stop") == 1)
    let second = try #require(backend.lastSync)
    #expect(backend.syncs.count == 2)
    #expect(await second.calls == ["followLifecycle", "discover"])
    // The old sync's late states are ignored; the new one's discovery starts its home sync again.
    await second.finishDiscovery()
    await eventually { await second.count("startHome") == 1 }
    await first.publish { $0.outage = true }
    try await Task.sleep(for: .milliseconds(50))
    #expect(!session.state.outage)
  }

  @Test func aSettingThatCannotBeSavedKeepsTheSync() async throws {
    let (session, sync) = try await started()
    backend.failSaving = true
    var settings = session.settings
    settings.outboxBudget = 12
    await #expect(throws: (any Error).self) { try await session.apply(settings) }
    #expect(session.settings == SyncSettings())
    #expect(await sync.count("stop") == 0)
  }

  @Test func stopEndsTheSyncOnceAndIgnoresLaterStates() async throws {
    let (session, sync) = try await started()
    await session.stop()
    await session.stop()
    #expect(await sync.count("stop") == 1)
    await sync.finishDiscovery()
    try await Task.sleep(for: .milliseconds(50))
    #expect(session.state.discovery.phase == .idle)
  }
}
