import NostrKit
import NostrTestSupport
import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Which relays have answered of those a list without a post waits for (docs/spec.md, "While something loads").
@MainActor @Suite(.hangCap)
struct RelayWaitTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "relay-wait-alice")

  /// Of two relays one answers, and the other is waited for until `finishQueries()`.
  private func session(_ stored: [Event] = []) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = RecordingStore(stored)
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setHoldQueries(true)
    await sync.setAnswersPulls(true)
    return (session, sync)
  }

  @Test func aHashtagWithoutAPostSaysWhoAnswered() async throws {
    let (session, sync) = try await session()
    let model = ProfileTimelineModel(session: session, subject: .hashtag("walks"))
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.shown?.pulls?.first.answers == FakeSync.oneOfTwo }
    await sync.finishQueries()
    await eventually { model.shown?.pulls?.first.answers == nil }
  }

  /// A list with posts is read: what is still asked for says nothing.
  @Test func aHashtagWithPostsSaysNothing() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, tags: [["t", "walks"]], content: "a walk")
    let (session, sync) = try await session([post])
    let model = ProfileTimelineModel(session: session, subject: .hashtag("walks"))
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { await sync.heldQueryCount == 1 }
    await sync.finishQueries()
    await eventually { !model.newestRunning }
    #expect(model.shown?.pulls?.first.answers == nil)
  }

  @Test func aConversationSaysWhoAnswered() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let (session, sync) = try await session([post])
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.rows.pulls?.first.answers == FakeSync.oneOfTwo }
    await sync.setHoldQueries(false)
    await sync.finishQueries()
    await eventually { !model.asking && model.rows.pulls?.first.answers == nil }
  }
}

extension SearchModelTests {
  @Test func aSearchSaysWhoAnswered() async throws {
    let run = try await running([])
    defer { run.task.cancel() }
    await run.sync.setHoldQueries(true)
    await run.sync.setAnswersPulls(true)
    run.model.text = "walk"
    run.model.submit()
    await eventually { run.model.pulls.first.answers == FakeSync.oneOfTwo }
    await run.sync.finishQueries()
  }
}

extension HomeTimelineModelTests {
  @Test func aPullSaysWhoAnsweredUntilItEnds() async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    await sync.setHoldRefreshes(true)
    await sync.setAnswersPulls(true)
    source.refresh()
    await eventually { source.pulls?.relays.answers == FakeSync.oneOfTwo }
    await sync.finishRefresh()
    await eventually { !source.isRefreshing }
    source.tick(now: 2)
    #expect(source.pulls?.said == .nothingNew && source.pulls?.relays.answers == nil)
  }

  /// The first start: Home has no post yet, and each relay is asked for its newest page.
  @Test func homeWithoutAPostSaysWhoAnswered() async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let first = try #require(started?.pulls?.first)
    let relays = (1...3).map { RelayURL("wss://relay-\($0).example.com") }
    var plan = OutboxPlan()
    plan.relays = relays
    let summary = PlanSummary(plan, routes: [:])
    await sync.publish {
      ($0.plan, $0.resuming) = (summary, true)
      $0.relays[relays[0], default: RelayDiagnostics()].resumeResults = [.complete]
      $0.relays[relays[1], default: RelayDiagnostics()].resumeResults = [.incomplete(.timeLimit)]
    }
    await eventually { first.answers == RelayAnswers(asked: Set(relays), answered: [relays[0]]) }
    await sync.publish { $0.resuming = false }
    await eventually { first.answers == nil }
  }
}
