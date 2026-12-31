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
    await eventually { model.rows.pulls?.first.answers == FakeSync.oneOfTwo.goingOn }
    await sync.setHoldQueries(false)
    await sync.finishQueries()
    await eventually { !model.asking && model.rows.pulls?.first.answers == nil }
  }

  /// What a question brings has replies of its own, which the same relays are asked for next: that all of them answered
  /// is not the whole, also in a pull.
  @Test func aConversationIsNotThereWithItsFirstAnswers() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let (session, sync) = try await session([post])
    await sync.setAnswers(RelayAnswers(answered: FakeSync.oneOfTwo.asked))
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    let pulls = try #require(model.rows.pulls)
    await eventually { pulls.first.answers != nil }
    #expect(model.asking && (LoadingShare(pulls.first.answers)?.part ?? 0) < 1)
    model.rows.refresh()
    await eventually { pulls.relays.answers != nil }
    #expect(model.asking && (LoadingShare(pulls.relays.answers)?.part ?? 0) < 1)
    await sync.finishQueries()
    await eventually { !model.asking }
  }

  /// Mentions and Messages ask each relay on, page after page, and one relay for more than one thing: it is there with
  /// the last of them.
  @Test func aRelayIsThereWithTheLastThatItWasAskedFor() async {
    let relays = (1...3).map { RelayURL("wss://\($0).relay.example.com") }
    let posts = [100, 200, 300].map { alice.sign(createdAt: $0, kind: 1, content: "note \($0)") }
    let sync = FakeSync()
    await sync.setAnswersPulls(true)
    await sync.setInbox(relays[0]) { ($0.posts, $0.limit, $0.isSlow) = (posts, 2, true) }
    func spec(_ relay: RelayURL, _ kind: Int = 1) -> QuerySpec {
      var spec = QuerySpec(authors: [], kinds: [kind], pages: 1)
      spec.relays = [relay]
      return spec
    }
    await sync.setInbox(relays[1]) { $0.isDown = true }
    let specs = [spec(relays[0]), spec(relays[1]), spec(relays[2]), spec(relays[2], 4), spec(relays[1], 4)]
    let host = PullHost { _ in await PullHost.sleep(.seconds(36_000)) }
    let wait = RelayWait()
    let round = PullRound(host, telling: wait)
    let asking = Task {
      await RelayLines(host).ask(
        specs, for: RelayStretch(window: 0...400, lead: 0, questions: 3), of: sync, until: round
      ) { true }
    }
    await eventually { await sync.heldQueryCount == 1 && wait.answers?.answered.contains(relays[2]) == true }
    await sync.finishQueries(first: 1)
    // It is asked for the rest.
    await eventually { await sync.queries.count { $0.spec.relays == [relays[0]] } == 2 }
    await eventually { await sync.heldQueryCount == 1 }
    #expect(wait.answers == RelayAnswers(asked: Set(relays), answered: [relays[2]]))
    await sync.finishQueries()
    #expect(await asking.value == .asked(downTo: 0))
    #expect(wait.answers?.answered == [relays[0], relays[2]], "a silent relay counts as asked")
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

  /// The first start: Home has no post yet, and each relay is asked for its newest pages, one still for some of them.
  @Test func homeWithoutAPostSaysWhoAnswered() async throws {
    let (session, sync) = try await homeSession()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let first = try #require(started?.pulls?.first)
    let relays = (1...4).map { RelayURL("wss://\($0).relay.example.com") }
    var plan = OutboxPlan()
    plan.relays = relays
    let summary = PlanSummary(plan, routes: [:])
    await sync.publish {
      ($0.plan, $0.resuming) = (summary, true)
      $0.relays[relays[0], default: RelayDiagnostics()].resumeResults = [.complete]
      $0.relays[relays[1], default: RelayDiagnostics()].resumeResults = [.incomplete(.timeLimit)]
      $0.relays[relays[2], default: RelayDiagnostics()].resumeResults = [.complete]
      $0.resumingRelays = [relays[2], relays[3]]
    }
    await eventually { first.answers == RelayAnswers(asked: Set(relays), answered: [relays[0]]) }
    await sync.publish { $0.resuming = false }
    await eventually { first.answers == nil }
  }
}
