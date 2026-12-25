import NostrKit
import RelayCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// How a pull in Home ends (docs/spec.md, "A pull").
extension HomeTimelineModelTests {
  /// Of two relays one stays silent: the pull ends without it, and what it sends later is not lost.
  @Test func aPullEndsWithoutTheRelayThatStaysSilent() async throws {
    backend.waitsForNoOtherRelay()
    backend.timelineStore = RecordingStore([note(alice, 100)])
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually { await sync.storedSubscriberCount == 1 }
    await sync.setHoldRefreshes(true)
    await sync.setAnswersPulls(true)
    source.refresh()
    await eventually { !source.isRefreshing }
    source.tick(now: 2)
    #expect(source.pulls?.said == .nothingNew)
    #expect(await sync.heldRefreshCount == 1, "the relay is still waited for")
    let late = note(bob, 200)
    await sync.store([late])
    await sync.finishRefresh()
    await eventually { source.materializer.post(late.id) != nil }
    source.tick(now: 3)
    #expect(source.index(of: HomeTimelineSource.rowID(late.id)) != nil)
  }

  /// Whoever left Home before the pull ended, for another tab or another app, hears nothing of it on the return.
  @Test(arguments: [false, true]) func aPullThatWasLeftSaysNothing(leavesTheApp: Bool) async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    model.startFrames = { _ in }
    model.appeared()
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await sync.setHoldRefreshes(true)
    source.refresh()
    await eventually { await sync.heldRefreshCount == 1 }
    if leavesTheApp { model.sceneChanged(background: true) } else { model.disappeared() }
    await sync.finishRefresh()
    await eventually { !source.isRefreshing }
    if leavesTheApp { model.sceneChanged(background: false) } else { model.appeared() }
    source.tick(now: 3_600)
    #expect(source.pulls?.said == nil)
  }

  /// Without a network a pull says so at once, and asks nobody.
  @Test func aPullWithoutANetworkSaysSoAtOnce() async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await sync.publish { $0.paused = .networkPathDown }
    await eventually { session.state.paused == .networkPathDown }
    source.refresh()
    await eventually { !source.isRefreshing }
    source.tick(now: 2)
    #expect(source.pulls?.said == .noNetwork)
    #expect(await sync.count("refresh") == 0)
  }
}
