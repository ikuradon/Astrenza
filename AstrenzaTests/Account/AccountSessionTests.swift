import DebugTimelineWorld
import NostrKit
import RelayCore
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
    await sync.statesSettled()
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

  /// The new sync of a restart counts its questions from the start again: an answer to the banner that was on screen
  /// meanwhile is not an answer to that one's.
  @Test func anAnswerGoesToTheSyncWhoseRelayAsked() async throws {
    let (session, first) = try await started()
    let relay = RelayURL("wss://relay.example.com")
    let question = AuthQuestion(id: AuthQuestionID(value: 1), relay: relay, account: FixtureData.account)
    await first.publish { $0.authQuestions = [question] }
    await eventually { session.relayQuestion != nil }
    let shown = try #require(session.relayQuestion)
    #expect(shown.relayName == "relay.example.com")
    var settings = session.settings
    settings.outboxBudget = 12
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    try #require(second !== first)
    #expect(session.relayQuestion == nil)
    await shown.answer(.allow)
    #expect(await first.authAnswers == [question.id: .allow])
    #expect(await second.authAnswers.isEmpty)
  }

  /// On the screen the two look the same once they are tapped: the question goes.
  @Test(arguments: [("Allow", AuthAnswer.allow), ("Don't allow", .deny)])
  func aButtonUnderARelaysQuestionGivesTheAnswerOnIt(title: String, answer: AuthAnswer) async throws {
    let sync = FakeSync()
    let question = AuthQuestion(
      id: AuthQuestionID(value: 1), relay: RelayURL("wss://relay.example.com"), account: FixtureData.account)
    let choices = RelayQuestion(question: question, sync: sync).choices
    await (try #require(choices.first { $0.title.key == title })).take()
    #expect(await sync.authAnswers == [question.id: answer])
  }

  /// The action buttons show what the account did before this launch and what the sync stores while it runs, also after
  /// a restart with new settings.
  @Test func theActionButtonsFollowTheAccountsOwnEvents() async throws {
    let me = TestSigner(label: "session-own")
    let posts = (0..<3).map { TestSigner(label: "session-other").sign(createdAt: $0, kind: 1, content: "post") }
    func like(_ post: Event) -> Event {
      me.sign(createdAt: 100, kind: 7, tags: [["e", post.id.hex]], content: "+")
    }
    let store = RecordingStore([like(posts[0])])
    backend.timelineStore = store
    let session = try AccountSession(account: me.publicKey, backend: backend)
    await session.start()
    let own = session.ownActivity
    #expect(!own.isReacted(posts[0].id))
    let first = try #require(backend.lastSync)
    await first.finishDiscovery(account: me.publicKey)
    await session.startHome()
    await eventually { own.isReacted(posts[0].id) }
    await first.store([like(posts[1])])
    await eventually { own.isReacted(posts[1].id) }
    #expect(store.reads.allSatisfy { !$0.onMain }, "the account's events were read on the main thread")

    var settings = session.settings
    settings.mode = .ownRelays
    try await session.apply(settings)
    let second = try #require(backend.lastSync)
    #expect(second !== first)
    await second.finishDiscovery(account: me.publicKey)
    await eventually { await second.count("startHome") == 1 }
    await second.store([like(posts[2])])
    await eventually { own.isReacted(posts[2].id) }
    #expect(own.isReacted(posts[1].id), "the restart forgot a reaction")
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
    #expect(await second.calls == ["followLifecycle", "launch"])
    // The old sync's late states are ignored; the new one's discovery starts its home sync again.
    await second.finishDiscovery()
    await eventually { await second.count("startHome") == 1 }
    await first.publish { $0.outage = true }
    await first.statesSettled()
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
    await sync.statesSettled()
    #expect(session.state.discovery.phase == .idle)
  }
}
