import DebugTimelineWorld
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The account's mutes in Home and on a profile (spec "Mutes"): the models hand them to their lists and to the reads.
extension HomeTimelineModelTests {
  @Test func theAccountsMutesReachHomeAndEveryBatchAndPull() async throws {
    let store = RecordingStore([note(alice, 100), note(bob, 200)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    let mutes = session.mutes
    await mutes.load()
    try mutes.mute(.person, bob.publicKey.hex, for: .forGood)
    let model = HomeTimelineModel(session: session)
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
    for item in mutes.items { mutes.remove(item) }
    try mutes.mute(.person, alice.publicKey.hex, for: .forGood)
    model.setMutes(mutes.rules)
    await eventually { source.materializer.post(note(alice, 100).id)?.mute == .dimmed }
    #expect(shown() == [400, 100])
    source.refresh()
    await eventually { !source.isRefreshing }
    #expect(shown() == [300, 200])
    // One he hides goes at once, and the list knows the rules that say so.
    #expect(mutes.hide(.id(note(bob, 300).id)))
    source.perform(.hide(note(bob, 300).id, row: note(bob, 300).id))
    #expect(shown() == [200] && source.mutes.rules.posts == [.id(note(bob, 300).id)])
  }

  @Test func aPullOnTheProfileOfAMutedPersonReachesBothTabs() async throws {
    let store = RecordingStore([note(alice, 100), note(alice, 200)])
    backend.timelineStore = store
    let (session, sync) = try await homeSession()
    await sync.setAnswerStore(store)
    await sync.setCovered([0...10_000])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = Task { await model.run() }
    defer { task.cancel() }
    await eventually { model.replies != nil && model.endsHandled >= 1 && !model.newestRunning }
    func collapsed(_ list: HomeTimelineSource?) -> [Bool] {
      list?.tick(now: 3)
      return (list?.rowIDs ?? []).compactMap { list?.post($0).map { $0.mute == .collapsed } }
    }
    #expect(collapsed(model.posts) == [false, false])
    try session.mutes.mute(.person, alice.publicKey.hex, for: .forGood)
    let list = try #require(model.shown)
    list.refresh()
    await eventually { !list.isRefreshing }
    #expect(collapsed(model.posts) == [true, true])
    #expect(collapsed(model.replies) == [true, true])
  }
}
