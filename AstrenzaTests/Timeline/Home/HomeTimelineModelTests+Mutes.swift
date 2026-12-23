import DebugTimelineWorld
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The mutes of an account, as they change.
@MainActor
private final class AccountRules {
  var now: MuteRules

  init(_ rules: MuteRules) { now = rules }
}

/// The account's mutes in Home and on a profile (spec "Mutes"): the models hand them to their lists and to the reads.
extension HomeTimelineModelTests {
  private func rules(muting person: TestSigner, version: Int) -> MuteRules {
    MuteRules(
      [MuteItem(kind: .person, value: person.publicKey.hex)], account: nil, at: 0, version: version)
  }

  @Test func theAccountsMutesReachHomeAndEveryBatchAndPull() async throws {
    let store = RecordingStore([note(alice, 100), note(bob, 200)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let mutes = AccountRules(rules(muting: bob, version: 1))
    let model = HomeTimelineModel(session: session) { mutes.now }
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    func shown() -> [Int64] {
      source.tick(now: 2)
      return source.rowIDs.compactMap { source.post($0)?.createdAt }
    }
    #expect(shown() == [100])
    await eventually { await sync.storedSubscriberCount == 1 }
    let batch = [note(bob, 300), note(alice, 400)]
    store.add(batch)
    await sync.store(batch)
    await eventually { shown() == [400, 100] }

    // Alice muted in place of Bob: hers dim, and the pull changes them for his.
    mutes.now = rules(muting: alice, version: 2)
    model.setMutes(mutes.now)
    await eventually { source.materializer.post(note(alice, 100).id)?.mute == .dimmed }
    #expect(shown() == [400, 100])
    source.refresh()
    await eventually { !source.isRefreshing }
    #expect(shown() == [300, 200])
  }

  @Test func aPullOnTheProfileOfAMutedPersonReachesBothTabs() async throws {
    let store = RecordingStore([note(alice, 100), note(alice, 200)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    await sync.setAnswerStore(store)
    await sync.setCovered([0...10_000])
    let mutes = AccountRules(.none)
    let model = ProfileTimelineModel(session: session, author: alice.publicKey, mutes: { mutes.now })
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.replies != nil && model.endsHandled >= 1 && !model.newestRunning }
    func collapsed(_ list: HomeTimelineSource?) -> [Bool] {
      list?.tick(now: 3)
      return (list?.rowIDs ?? []).compactMap { list?.post($0).map { $0.mute == .collapsed } }
    }
    #expect(collapsed(model.posts) == [false, false])
    mutes.now = rules(muting: alice, version: 1)
    let list = try #require(model.shown)
    list.refresh()
    await eventually { !list.isRefreshing }
    #expect(collapsed(model.posts) == [true, true])
    #expect(collapsed(model.replies) == [true, true])
  }
}
