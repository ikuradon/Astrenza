import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// The user's own timelines in Home's place (docs/spec.md, "Timelines"): one list at a time over the same sync, each
/// opening where it was left.
@MainActor @Suite(.hangCap)
struct TimelineSwitchTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "switch-alice")

  private func note(_ second: Int64, _ text: String = "words") -> Event {
    alice.sign(createdAt: second, kind: 1, content: "\(text) \(second)")
  }
  private func picture(_ second: Int64) -> Event { note(second, "https://example.com/a.jpg") }

  private func tabs() async throws -> (AccountTabsModel, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey])
    await sync.finishDiscovery()
    await session.startHome()
    await eventually { session.homeStarts == 1 }
    return (AccountTabsModel(session: session), sync)
  }

  /// The list the Home tab shows once it is another than `left`, its first rows applied.
  private func list(_ tabs: AccountTabsModel, after left: HomeTimelineSource? = nil) async throws -> HomeTimelineSource
  {
    await eventually { tabs.home.source != nil && tabs.home.source !== left }
    let source = try #require(tabs.home.source)
    source.tick(now: 1)
    return source
  }

  private func posts(_ source: HomeTimelineSource) -> [Int64] {
    source.rowIDs.compactMap { source.post($0)?.createdAt }
  }

  @Test func aChosenTimelineTakesHomesPlaceAndHomeOpensWhereItWasLeft() async throws {
    let store = RecordingStore([note(1_000), picture(900), note(800), picture(700)])
    backend.timelineStore = store
    let (tabs, sync) = try await tabs()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    let home = try await list(tabs)
    #expect(posts(home) == [1_000, 900, 800, 700])
    home.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(note(800).id), offset: -12)

    tabs.timelines.add(.home(HomeCondition(.media)))
    let media = try #require(tabs.timelines.listed.first)
    #expect(tabs.home.timeline == nil, "adding one does not leave Home")
    tabs.timelines.show(media.id)
    #expect(tabs.home.timeline?.id == media.id)
    let pictures = try await list(tabs, after: home)
    #expect(posts(pictures) == [900, 700])
    let arrived = [note(1_100), picture(1_200)]
    store.add(arrived)
    await sync.store(arrived)
    await eventually {
      pictures.tick(now: 2)
      return posts(pictures) == [1_200, 900, 700]
    }
    #expect(home.rows.count { $0.content.isPost } == 4, "the list that was left was fed on")

    tabs.timelines.show(nil)
    let back = try await list(tabs, after: pictures)
    #expect(posts(back) == [1_200, 1_100, 1_000, 900, 800, 700])
    #expect(back.pendingRestore == home.readingAnchor && home.readingAnchor?.offset == -12)
    #expect(tabs.homeRuns == 1 && backend.syncs.count == 1)
  }

  /// Back on Home before its place was saved: it is read after the save, or Home would open where it was before.
  @Test func switchingBackAtOnceWaitsForThePlace() async throws {
    let places = HeldHomePosition()
    (backend.positions, backend.timelineStore) = (places, RecordingStore([note(1_000), note(800)]))
    let (tabs, _) = try await tabs()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    let home = try await list(tabs)
    home.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(note(800).id), offset: 0)
    tabs.timelines.add(.home(HomeCondition(.links)))
    places.setHolding(true)
    defer { places.setHolding(false) }
    tabs.timelines.show(tabs.timelines.listed.first?.id)
    tabs.timelines.show(nil)
    await eventually { places.log == ["read", "saving"] }
    places.setHolding(false)
    let back = try await list(tabs, after: home)
    #expect(places.log.prefix(4) == ["read", "saving", "saved", "read"])
    #expect(back.pendingRestore == home.readingAnchor)
  }

  @Test func theAppOpensOnTheTimelineShownAndADeletedOnesPlaceGoes() async throws {
    backend.timelineStore = RecordingStore([note(1_000), picture(900)])
    let (first, _) = try await tabs()
    first.timelines.add(.home(HomeCondition(.reposts)))
    first.timelines.add(.home(HomeCondition(.media)))
    let media = try #require(first.timelines.listed.last)
    first.timelines.show(media.id)

    let (tabs, _) = try await tabs()
    #expect(tabs.home.timeline?.id == media.id)
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    let pictures = try await list(tabs)
    #expect(posts(pictures) == [900])
    pictures.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(picture(900).id), offset: 0)
    #expect(backend.userTimelines.places(of: FixtureData.account) == [media.place])
    tabs.timelines.delete(at: [1])
    #expect(tabs.home.timeline == nil && tabs.timelines.listed.count == 1)
    #expect(posts(try await list(tabs, after: pictures)) == [1_000, 900])
    await eventually { backend.userTimelines.places(of: FixtureData.account).isEmpty }
    let other = TimelinesModel(account: alice.publicKey, store: backend.userTimelines)
    #expect(other.listed.isEmpty, "another account has its own")
  }

  /// A timeline stored before conditions could be combined opens where it was left. With other conditions it stays at
  /// that post, or goes to the next older one that still fits, and the relays are asked for nothing new.
  @Test func otherConditionsKeepThePlace() async throws {
    let stored = #"{"shown":"a","timelines":[{"id":"a","kind":"words","words":"words","name":"Mine"}]}"#
    backend.userTimelines.saveUserTimelines(Data(stored.utf8), of: FixtureData.account)
    let tea = note(800, "words tea")
    backend.timelineStore = RecordingStore([note(1_000), note(900, "tea"), tea, note(700), note(600, "words tea")])
    let (tabs, _) = try await tabs()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    let words = try await list(tabs)
    #expect(posts(words) == [1_000, 800, 700, 600])
    let place = TimelineAnchor(rowID: HomeTimelineSource.rowID(tea.id), offset: -12)
    words.readingAnchor = place

    tabs.timelines.change("a", to: .home(HomeCondition(words: SearchWords("tea"))))
    let narrower = try await list(tabs, after: words)
    #expect(posts(narrower) == [900, 800, 600])
    #expect(narrower.pendingRestore == place)
    narrower.readingAnchor = place

    tabs.timelines.change("a", to: .home(HomeCondition(words: SearchWords("words"), without: SearchWords("tea"))))
    let without = try await list(tabs, after: narrower)
    #expect(posts(without) == [1_000, 700])
    #expect(without.pendingRestore?.rowID == HomeTimelineSource.rowID(note(700).id))
    #expect(tabs.timelines.title == "Mine" && tabs.homeRuns == 1 && backend.syncs.count == 1)
    tabs.timelines.rename("a", to: "Yours")
    #expect(tabs.home.source === without, "a name makes no new list")
    tabs.timelines.rename("a", to: "nsec1" + String(repeating: "q", count: 58))
    #expect(tabs.timelines.title == "Yours", "a private key is no name")
  }

  /// Without a name of its own, by all that it asks for.
  @Test func aTimelineIsCalledByWhatItShows() throws {
    let timelines = TimelinesModel(account: alice.publicKey, store: backend.userTimelines)
    timelines.add(
      .home(
        HomeCondition(
          .links, words: SearchWords("synthetic"), without: SearchWords("word1"), languages: ["en"])))
    let tagged = Filter(kinds: [1], tagValues: ["t": ["synthetic"]])
    let filter = try #require(PostFilter(relays: [RelayURL("wss://relay.example.com")], posts: tagged))
    timelines.add(.own(.filter(filter)))
    #expect(
      timelines.listed.map(timelines.title(of:)) == [
        "Links · synthetic · without word1 · English", "relay.example.com · #synthetic",
      ])
  }

  // MARK: A hashtag

  /// Anybody's posts with it, on a timeline that is Home in everything else; what it stored stays out of Home.
  @Test func aHashtagTakesHomesPlaceAndItsPostsStayOutOfHome() async throws {
    let bob = TestSigner(label: "switch-bob")
    let tagged = { (second: Int64) in bob.sign(createdAt: second, kind: 1, tags: [["t", "nostr"]], content: "tagged") }
    let store = RecordingStore([note(1_000), tagged(900), tagged(700)])
    backend.timelineStore = store
    let (tabs, sync) = try await tabs()
    tabs.timelines.addAndAnnounce(.hashtag("nostr"))
    tabs.timelines.addAndAnnounce(.hashtag("nostr"))
    #expect(tabs.timelines.listed.count == 1)
    tabs.timelines.show(tabs.timelines.listed.first?.id)
    #expect(tabs.timelines.title == "#nostr")
    tabs.timelines.add(.own(.hashtag("nostr"), HomeCondition(.media)))
    #expect(tabs.timelines.listed.map(tabs.timelines.title(of:)) == ["#nostr", "#nostr · Media"])
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    await eventually { await sync.opened.count == 1 }
    let own = try #require(await sync.opened.first)
    await own.find(nil)
    let list = try await list(tabs)
    #expect(posts(list) == [900, 700])
    let live = [tagged(1_200), note(1_300)]
    store.add(live)
    await sync.store(live)
    await eventually {
      list.tick(now: 2)
      return posts(list) == [1_200, 900, 700]
    }
    list.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(tagged(700).id), offset: -5)

    tabs.timelines.show(nil)
    let home = try await self.list(tabs, after: list)
    #expect(posts(home) == [1_300, 1_000])
    #expect(await own.isClosed)
    tabs.timelines.show(tabs.timelines.listed.first?.id)
    await eventually { await sync.opened.count == 2 }
    await sync.opened.last?.find(nil)
    #expect(try await self.list(tabs, after: home).pendingRestore == list.readingAnchor)
  }

  // MARK: Somebody else's Home

  /// Bob, whom the account does not follow, follows Alice, whom it does, and Carol. What the second sync stored stays
  /// out of Home, whose posts are in both.
  @Test func somebodysHomeShowsTheirPeopleAndStaysOutOfHome() async throws {
    let (bob, carol) = (TestSigner(label: "switch-bob"), TestSigner(label: "switch-carol"))
    let ofCarol = { (second: Int64) in carol.sign(createdAt: second, kind: 1, content: "carol \(second)") }
    let store = RecordingStore([note(1_000), note(800)])
    backend.timelineStore = store
    let (tabs, sync) = try await tabs()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    let home = try await list(tabs)

    tabs.timelines.addAndAnnounce(.home(of: bob.publicKey))
    let added = try #require(tabs.timelines.announced)
    tabs.showHome(added)
    await eventually { await sync.opened.count == 1 }
    let own = try #require(await sync.opened.first)
    await eventually { tabs.home.looksForPeople }
    let profile = bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob"}"#)
    store.add([ofCarol(900), profile])
    await own.find([alice.publicKey, carol.publicKey, bob.publicKey])
    let theirs = try await list(tabs, after: home)
    #expect(posts(theirs) == [1_000, 900, 800])
    tabs.timelines.readNames()
    #expect(tabs.timelines.title == "Bob’s Home")
    let live = [ofCarol(1_200), note(1_100)]
    store.add(live)
    await sync.store(live)
    await eventually {
      theirs.tick(now: 2)
      return posts(theirs) == [1_200, 1_100, 1_000, 900, 800]
    }

    tabs.timelines.show(nil)
    let back = try await list(tabs, after: theirs)
    #expect(posts(back) == [1_100, 1_000, 800])
    #expect(await own.isClosed)
  }

  /// Their new follow list is taken over as Home takes the account's: not while the timeline is on screen.
  @Test func aNewFollowListOfThatPersonWaitsUntilTheTimelineLeavesTheScreen() async throws {
    let (bob, carol) = (TestSigner(label: "switch-bob"), TestSigner(label: "switch-carol"))
    backend.timelineStore = RecordingStore([
      note(1_000), carol.sign(createdAt: 900, kind: 1, content: "carol"),
    ])
    let (tabs, sync) = try await tabs()
    tabs.timelines.add(.own(.home(of: bob.publicKey)))
    tabs.timelines.show(tabs.timelines.listed.first?.id)
    tabs.home.appeared()
    let run = Task { await tabs.runHome() }
    defer { run.cancel() }
    await eventually { await sync.opened.count == 1 }
    let own = try #require(await sync.opened.first)
    await own.find([alice.publicKey])
    let theirs = try await list(tabs)
    #expect(posts(theirs) == [1_000])
    await own.find([alice.publicKey, carol.publicKey])
    await eventually { tabs.home.followsSwaps == 1 }
    #expect(tabs.home.source === theirs)
    tabs.home.disappeared()
    #expect(posts(try await list(tabs, after: theirs)) == [1_000, 900])
    #expect(await sync.opened.count == 1, "the same sync goes on")
  }
}
