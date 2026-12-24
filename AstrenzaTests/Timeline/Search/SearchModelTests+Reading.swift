import DebugTimelineWorld
import HomeTimeline
import NostrKit
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// How the search reads the store, and what comes in meanwhile.
extension SearchModelTests {
  /// The first posts show before the whole store was read, and what the relays find waits for those alone.
  @Test func theFirstPostsShowBeforeTheWholeStoreWasRead() async throws {
    let depth = SearchFeed.step * SearchFeed.stepLimit
    let (new, old) = (note(20_000, "walk now"), note(1, "walk long ago"))
    let run = try await running([new] + (0..<depth).map { note(Int64(10_000 - $0), "synthetic") } + [old])
    let (model, store) = (run.model, try #require(backend.timelineStore as? RecordingStore))
    defer {
      store.setHolding(false)
      run.task.cancel()
    }
    let find = note(5_000, "walk of somebody else", by: bob)
    await run.sync.setSearchFinds([[find]])
    store.setHolding { $0.kinds == [1] && ($0.until ?? .max) < 10_000 - Int64(depth) + 100 }
    model.text = "walk"
    await eventually { !model.source.stored.isEmpty }
    // It ends while the rest of the store is still to be read.
    await model.reading?.value
    #expect(model.source.stored == [new.id] && model.isReading)

    model.submit()
    store.setHolding(false)
    await eventually { !model.isReading }
    await eventually { if case .ended = model.asking { true } else { false } }
    #expect(model.source.stored == [new.id, old.id] && model.source.found == [find.id])
    #expect(!model.hasMore)
  }

  /// A post that was being read when its author was muted dims like the ones that showed.
  @Test func aMuteSetWhileTheStoreIsReadReachesThePageRead() async throws {
    let posts = [note(200, "walk", by: bob), note(100, "walk")]
    let run = try await running(posts)
    let (model, store) = (run.model, try #require(backend.timelineStore as? RecordingStore))
    defer {
      store.setHolding(false)
      run.task.cancel()
    }
    store.setHolding { $0.kinds == [1] }
    model.text = "walk"
    await eventually { store.reads.contains { $0.filter.kinds == [1] } }
    model.setMutes(
      MuteRules(
        [MuteItem(kind: .person, value: bob.publicKey.hex)], account: FixtureData.account, at: 0, version: 99))
    store.setHolding(false)
    await eventually { model.source.post(posts[0].id)?.mute == .dimmed }
    #expect(model.source.post(posts[1].id)?.mute == HomeMute.none)
  }

  /// How strongly to fold was changed with the words still in the field: once relays are asked for them all that is listed
  /// goes by the new choice, so of one person the posts of this device and those the relays find count together.
  @Test func askingRelaysFoldsAsTheSettingsSayByNow() async throws {
    let me = TestSigner(label: "search-model-me")
    let follows = me.sign(createdAt: 1, kind: 3, tags: [["p", bob.publicKey.hex]], content: "")
    let tags = (0..<30).map { NostrKit.Tag(["t", "tag\($0)"]) }
    let many = alice.sign(createdAt: 1, kind: 1, tags: tags, content: "walk")
    let few = (0..<SpamRules.mostPosts).map { note(Int64(1_000 - $0), "walk \($0)") }
    let run = try await running([follows, many] + few, account: me.publicKey)
    defer { run.task.cancel() }
    let (model, find) = (run.model, note(2_000, "one more walk"))
    await run.sync.setSearchFinds([[find]])
    func mutes() -> [HomeMute] { (model.source.stored + model.source.found).compactMap { model.source.post($0)?.mute } }
    model.text = "walk"
    await eventually { !model.isReading }
    let whole = few.map { _ in HomeMute.none }
    #expect(mutes() == whole + [.folded(.manyHashtags)])

    var settings = model.session.settings
    for (folding, asked) in [
      (SyncSettings.SpamFolding.strong, whole + [.folded(.manyHashtags), .folded(.manyPosts)]),
      (.off, whole + [.none, .none]),
    ] {
      let before = mutes()
      settings.spamFolding = folding
      try await model.session.apply(settings)
      #expect(mutes() == before, "it changed by itself")
      model.submit()
      await eventually { if case .ended = model.asking { !model.isReading } else { false } }
      #expect(model.source.found == [find.id] && mutes() == asked)
    }
  }

  /// A store that cannot be opened ends the search with a word about it, not with a spinner that never stops.
  @Test func aSearchThatCannotStartSaysSo() async throws {
    backend.failTimelineStore = true
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let model = SearchModel(session: session, pause: .zero)
    model.text = "walk"
    await model.run()
    #expect(!model.isReading && model.problem != nil)
    model.text = "walks"
    await eventually { !model.isReading }
  }

  /// The people the account follows are found by name though none of their posts was drawn: once the tab shows and a
  /// relay is read, the profiles the store lacks are asked for in pieces, once, and a search takes in who comes.
  @Test func thoseFollowedAreLookedUpWhenTheTabShows() async throws {
    let run = try await running([profile("Walker", of: alice)])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    let others = (1...60).map(HomeFixtures.key)
    await sync.setAuthors([alice.publicKey, bob.publicKey] + others)
    await sync.setRelayProfiles([profile("Walter", of: bob)])
    model.text = "wal"
    await eventually { !model.isReading }
    #expect(model.source.people.map(\.id) == [alice.publicKey])
    model.appeared()
    await sync.statesSettled()
    #expect(await sync.profileLookups.asked.isEmpty, "asked before any relay is read")

    let relay = searching
    await sync.publish { $0.relays[relay]?.liveSince = 1 }
    await eventually { model.source.people.count == 2 }
    #expect(model.text == "wal" && !model.isReading)
    await eventually { await sync.profileLookups.asked.count == 2 }
    #expect(await sync.profileLookups.asked.map(\.count) == [SearchModel.followsPiece, 11])
    #expect(await sync.profileLookups.asked.flatMap(\.self) == [bob.publicKey] + others)

    model.disappeared()
    model.appeared()
    await sync.statesSettled()
    #expect(await sync.profileLookups.asked.count == 2, "asked again for those not found")
  }
}
