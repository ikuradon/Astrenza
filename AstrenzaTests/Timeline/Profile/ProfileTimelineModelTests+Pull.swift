import NostrKit
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// How a pull on a profile ends (docs/spec.md, "A pull").
extension ProfileTimelineModelTests {
  /// Of two relays one stays silent: the pull ends without it, and what it sends later goes in without a pull.
  @Test func aPullEndsWithoutTheRelayThatStaysSilent() async throws {
    backend.waitsForNoOtherRelay()
    let (session, sync) = try await session(RecordingStore([note(100)]))
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    #expect(shownPosts(shown) == [100])
    await sync.setPostAnswers([FakeSync.QueryAnswer(events: [note(200)])])
    await sync.setHoldQueries(true)
    await sync.setAnswersPulls(true)
    shown.refresh()
    await eventually { !shown.isRefreshing }
    #expect(shownPosts(shown) == [100])
    #expect(shown.pulls?.said == .nothingNew)
    await sync.finishQueries()
    await eventually { shownPosts(shown) == [200, 100] }
  }

  /// A pull while the opening still asks: the relays that answered before it are asked again.
  @Test func aPullAsksAnew() async throws {
    let (session, sync) = try await session(RecordingStore([note(100)]))
    await sync.setHoldQueries(true)
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { await sync.postQueries.count == 1 && model.shown != nil }
    let shown = try #require(model.shown)
    #expect(shownPosts(shown) == [100])
    shown.refresh()
    await eventually { await sync.postQueries.count == 2 }
    #expect(shown.isRefreshing)
    await sync.finishQueries()
    await eventually { !shown.isRefreshing && !model.newestRunning }
    #expect(shownPosts(shown) == [100])
    #expect(shown.pulls?.said == .nothingNew)
  }
}
