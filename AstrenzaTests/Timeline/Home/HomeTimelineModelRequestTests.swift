import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// What a run of the Home timeline's model waits for (M2b-6c review r1, L1): a request ends at its own refresh mark.
@MainActor
struct HomeTimelineModelRequestTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "request-alice")
  let bob = TestSigner(label: "request-bob")

  private func note(_ signer: TestSigner, _ second: Int64) -> Event {
    signer.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

  private func homeSession() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey, bob.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (session, sync)
  }

  private func running(_ model: HomeTimelineModel, after previous: HomeTimelineSource? = nil) async -> (
    Task<Void, Never>, HomeTimelineSource?
  ) {
    let task = Task { await model.run() }
    await eventually { model.source.map { $0 !== previous } ?? false }
    guard let source = model.source else { return (task, nil) }
    source.tick(now: 1)
    return (task, source)
  }

  /// L1: a pull that ends while a gap load runs reads its own mark; the load still waits for its own, after the batch
  /// it stored, so the posts it brought reach the source before it ends.
  @Test func aRefreshMarkDoesNotEndAGapLoadsWait() async throws {
    let store = RecordingStore([note(alice, 1_000), note(bob, 100)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    await sync.publish { $0.gaps = [200...900] }
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually { await sync.storedSubscriberCount == 1 }
    let gap = HomeGap.rowID(lowerBound: 200)
    let load = { () -> HomeGap.Load? in
      guard case .homeGap(let shown) = source.row(gap)?.content else { return nil }
      return shown.load
    }
    await sync.setHoldFills(true)
    source.loadGap(gap)
    source.tick(now: 2)
    await eventually { await sync.heldFillCount == 1 }
    // A pull ends meanwhile: its mark is read.
    source.refresh()
    await eventually { !source.isRefreshing }
    // The fill stores a post, whose context read is slow, then ends.
    let loaded = note(bob, 500)
    store.setHolding(true)
    await sync.store([loaded])
    await sync.finishFills()
    try await Task.sleep(for: .milliseconds(100))
    source.tick(now: 3)
    #expect(load() == .loading, "the load ended before the batch it stored reached the source")
    store.setHolding(false)
    await eventually {
      source.tick(now: 4)
      return load() == .idle
    }
    #expect(source.index(of: HomeTimelineSource.rowID(loaded.id)) != nil)
    #expect(source.waitingLateCount == 0, "the loaded post waited as a late insert")
  }
}
