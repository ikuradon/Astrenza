import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

extension HomeTimelineModelTests {
  /// The rows above the end row.
  func ids(_ source: HomeTimelineSource) -> [TimelineRowID] {
    source.rowIDs.filter { $0 != HomeTimelineSource.gapRowID }
  }

  /// Near the end the sync is asked for the next slice of time, and what it stored shows below, with no tap.
  @Test func theEndLoadsOlderPostsFromTheSync() async throws {
    let store = RecordingStore([note(alice, 100_000)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let older = note(bob, 90_000)
    await sync.setAnswerStore(store)
    await sync.setOlderPosts([older])
    await sync.publish { $0.homeFloor = 95_000 }
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await eventually {
      source.readerComes()
      return source.row(at: 90_000) != nil
    }
    #expect(source.rowIDs.suffix(2) == [HomeTimelineSource.rowID(older.id), HomeTimelineSource.gapRowID])
    #expect(await sync.slices.first?.upperBound == 95_000)
  }
}
