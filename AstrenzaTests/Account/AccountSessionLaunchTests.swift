import Foundation
import NostrKit
import Sync
import Testing

@testable import Astrenza

/// Launch from the stored discovery snapshot (decision 0002, M2b-L): the account screen starts its sync from the
/// snapshot, Home starts at once without the loading card, and a background result with other follows rebuilds the
/// timeline once; the loading card is only for an account without a usable snapshot.
@MainActor @Suite(.hangCap)
struct AccountSessionLaunchTests {
  let backend = FakeBackend()

  /// What the sync publishes when it launched from a usable snapshot: a result in use, discovery running behind it.
  nonisolated static func fromSnapshot(_ state: inout SyncState) {
    state.discovery.phase = .finished
    state.discovery.account = FixtureData.summary(FixtureData.account)
    state.discovery.source = .snapshot
    state.discovery.background = .account
  }

  /// The remembered account's screen, launched (Home is asked for at launch), and its sync.
  struct Launched {
    let model: AppModel
    let session: AccountSession
    let sync: FakeSync
  }

  func launched() async throws -> Launched {
    backend.currentAccount = FixtureData.account
    let model = AppModel(backend: backend)
    guard case .account(let session) = model.screen else {
      Issue.record("expected the account screen")
      throw CancellationError()
    }
    await model.launch()
    return Launched(model: model, session: session, sync: try #require(backend.lastSync))
  }

  @Test func aLaunchWithASnapshotStartsHomeWithoutWaitingOrTheCard() async throws {
    let launch = try await launched()
    let (session, sync) = (launch.session, launch.sync)
    #expect(await sync.calls == ["followLifecycle", "launch"])
    #expect(await sync.count("startHome") == 0)
    #expect(HomeView.showsLoadingCard(session.state))
    await sync.publish(Self.fromSnapshot)
    await eventually { await sync.count("startHome") == 1 }
    #expect(session.homeStarts == 1)
    #expect(!HomeView.showsLoadingCard(session.state), "the card showed with a stored result in use")
    #expect(session.state.discovery.background == .account)
  }

  /// Without a usable snapshot the sync runs discovery first: the card shows, and Home waits for its result.
  @Test func withoutASnapshotTheCardShowsUntilDiscoveryFinished() async throws {
    let launch = try await launched()
    let (session, sync) = (launch.session, launch.sync)
    await sync.publish { $0.discovery.phase = .running(.relayLists) }
    await sync.statesSettled()
    #expect(HomeView.showsLoadingCard(session.state))
    #expect(await sync.count("startHome") == 0)
    await sync.finishDiscovery()
    await eventually { await sync.count("startHome") == 1 }
    #expect(!HomeView.showsLoadingCard(session.state))
  }

  /// A background result with other follows counts one follows swap, on the same home sync (Home rebuilds for it, not a
  /// new home sync); a result that changed only routes, and later states, count nothing.
  @Test func aSwapWithOtherFollowsCountsOneFollowsSwap() async throws {
    let launch = try await launched()
    let (session, sync) = (launch.session, launch.sync)
    await sync.publish(Self.fromSnapshot)
    await eventually { session.homeStarts == 1 }
    await sync.publish {
      $0.discovery.background = nil
      $0.discovery.source = .discovery
      $0.discovery.changes = 1
      $0.discovery.followsChanges = 1
    }
    await eventually { session.followsSwaps == 1 }
    await sync.publish { $0.notes = [] }
    await sync.publish { $0.discovery.changes = 2 }
    await sync.statesSettled()
    #expect(session.followsSwaps == 1, "another follows swap was counted")
    #expect(session.homeStarts == 1, "the swap started another timeline run")
    #expect(await sync.count("startHome") == 1, "the swap started another home sync")
    #expect(await sync.count("launch") == 1)
    #expect(await sync.count("discover") == 0)
    #expect(backend.syncs.count == 1)
  }

  /// A swap before Home was asked for counts nothing: the timeline built later reads the new follows anyway.
  @Test func aSwapBeforeHomeStartedRebuildsNothing() async throws {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start(snapshot: true)
    let sync = try #require(backend.lastSync)
    await sync.publish(Self.fromSnapshot)
    await sync.statesSettled()
    await sync.publish {
      $0.discovery.background = nil
      $0.discovery.followsChanges = 1
    }
    await sync.statesSettled()
    #expect(session.homeStarts == 0)
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    await sync.publish { $0.notes = [] }
    await sync.statesSettled()
    #expect(session.homeStarts == 1)
    #expect(session.followsSwaps == 0)
  }

  /// A settings restart starts the new sync from the snapshot too; its own count of follow changes starts again.
  @Test func aRestartLaunchesFromTheSnapshotAndCountsItsOwnSwaps() async throws {
    let launch = try await launched()
    let (session, first) = (launch.session, launch.sync)
    await first.publish(Self.fromSnapshot)
    await eventually { session.homeStarts == 1 }
    await first.publish { $0.discovery.followsChanges = 1 }
    await eventually { session.followsSwaps == 1 }
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(await second.calls == ["followLifecycle", "launch"])
    await second.publish(Self.fromSnapshot)
    await eventually { await second.count("startHome") == 1 }
    await eventually { session.homeStarts == 2 }
    await second.publish { $0.discovery.followsChanges = 1 }
    await eventually { session.followsSwaps == 2 }
  }
}
