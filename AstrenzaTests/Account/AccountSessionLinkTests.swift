import NostrKit
import RelayPool
import Sync
import Testing

@testable import Astrenza

@MainActor @Suite(.hangCap)
struct AccountSessionLinkTests {
  let backend = FakeBackend()

  func started() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    return (session, try #require(backend.lastSync))
  }

  @Test func anOfflinePathDoesNotTurnMobileDataModeOff() async throws {
    let (session, sync) = try await started()
    backend.send(.cellular)
    await eventually { await sync.mobileData == [true] }
    backend.send(NetworkPathStatus(available: false))
    backend.send(.cellular)
    await eventually { await sync.paths.count == 3 }
    #expect(await sync.mobileData == [true, true])
    #expect(session.mobileData(for: .cellular))
  }

  /// Mobile data mode is set before the path, so the replan after the path comes back uses the mobile budget.
  @Test func mobileDataModeIsSetBeforeThePathComesBack() async throws {
    let (session, sync) = try await started()
    backend.send(.cellular)
    backend.send(NetworkPathStatus(available: false))
    backend.send(.wifi)
    await eventually { await sync.paths.count == 3 }
    #expect(
      await sync.linkCalls == [
        "mobile data true", "path up", "path down", "mobile data false", "path up",
      ])
    #expect(!session.stopped)
  }

  @Test func aModeChangeWhileOfflineWaitsForThePath() async throws {
    let (session, sync) = try await started()
    backend.send(NetworkPathStatus(available: false))
    await eventually { await sync.paths.count == 1 }
    var settings = session.settings
    settings.mobileDataMode = .on
    try await session.apply(settings)
    #expect(await sync.mobileData.isEmpty)
    backend.send(.wifi)
    await eventually { await sync.mobileData == [true] }
  }
}
