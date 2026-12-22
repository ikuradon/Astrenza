import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A profile's model on the session's fake sync, and what its tests read: the rows of "With replies" and the end row.
@MainActor
final class ProfileModelHarness {
  let backend = FakeBackend()
  let alice: TestSigner
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID
  private var now = 0.0

  init(label: String) {
    alice = TestSigner(label: label)
  }

  func note(_ second: Int64) -> Event { alice.sign(createdAt: second, kind: 1, content: "note \(second)") }

  func session(_ store: RecordingStore) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (session, sync)
  }

  /// Runs the model until its lists exist and `ends` query ends were handled, with the newest query done.
  func running(_ model: ProfileTimelineModel, ends: Int = 1) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { model.replies != nil && model.endsHandled >= ends && !model.newestRunning }
    return task
  }

  /// Stores `events` as the sync would, and waits until the lists took the last one.
  func store(_ events: [Event], in store: RecordingStore, _ sync: FakeSync, model: ProfileTimelineModel) async {
    store.add(events)
    await sync.store(events)
    guard let last = events.last else { return }
    await eventually { model.replies?.materializer.post(last.id) != nil }
  }

  /// The rows of "With replies" after a tick: posts by their time, a gap row (a profile has none) by its id.
  func rows(_ model: ProfileTimelineModel) -> [String] {
    guard let list = model.replies else { return [] }
    now += 1.0 / 60
    list.tick(now: now)
    return list.rowIDs.compactMap { id in
      if id == header || id == end { return nil }
      return list.post(id).map { "\($0.createdAt)" } ?? id.rawValue
    }
  }

  /// The end row after a tick.
  func end(_ model: ProfileTimelineModel) -> TimelineEnd? {
    _ = rows(model)
    guard case .end(let end) = model.replies?.row(end)?.content else { return nil }
    return end
  }

  /// Ended with no relay answering: nothing claimed.
  static let unanswered = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])
}

extension HomeTimelineSource {
  /// The reader comes near `row` for one tick: by default the end row.
  func readerComes(near row: TimelineRowID = HomeTimelineSource.gapRowID, now: Double = 1) {
    let (before, hold) = (growthHold, FakeHold())
    hold.distance = { $0 == row ? 0 : 10 }
    growthHold = hold
    tick(now: now)
    growthHold = before
    withExtendedLifetime(hold) {}
  }

  /// The row of the post of `second`.
  func row(at second: Int64) -> TimelineRowID? {
    materializer.order.first { $0.createdAt == second }.map { Self.rowID($0.id) }
  }
}
