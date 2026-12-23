import HomeTimeline
import NostrKit
import Testing

@testable import TimelineSources

/// Mutes and what the list reads or gets after them: nothing is lost, and nothing stays muted for what was known before.
extension HomeMuteTests {
  /// The page ends in muted posts, so the next one starts far below the last post shown.
  @Test func aPostBelowTheLastOneShownIsNotLostAmongMutedPosts() async throws {
    let page = Int64(HomeStoreReads.pageLimit)
    let shown = (0..<(page - 10)).map { Self.note(2_000 + $0, by: Self.alice) }
    let muted = (0..<10).map { Self.note(1_020 + $0, by: Self.bob) }
    let list = try await List(shown + muted + [Self.note(500, by: Self.alice)], mutes: Self.rules(1))
    try #require(list.posts.last == 2_000 && list.source.materializer.closed)
    try await list.deliver([Self.note(1_500, by: Self.alice)])
    #expect(list.posts.last == 1_500)
    list.hold.distance = 0
    await list.readAll()
    #expect(list.posts.suffix(3) == [2_000, 1_500, 500])
  }

  @Test func aPostThatArrivedBelowTheListWhileMutedShowsAfterTheMute() async throws {
    let page = Int64(HomeStoreReads.pageLimit)
    let events = (0...page).map { Self.note(2_000 + $0, by: Self.alice) }
    let list = try await List(events, mutes: Self.rules(1))
    try await list.deliver([Self.note(1_000, by: Self.bob)])
    await list.setMutes(Self.rules(2, mutesBob: false))
    await list.pull()
    list.hold.distance = 0
    await list.readAll()
    #expect(list.posts.suffix(2) == [2_000, 1_000])
  }

  @Test func whatNamesAPostAfterItsMuteDrawsItBeforeThePull() async throws {
    let note = Self.note(100, by: Self.bob)
    let list = try await List([note, Self.note(50, by: Self.alice)], mutes: Self.rules(1))
    await list.setMutes(Self.rules(2, mutesBob: false))
    let (repost, quote) = (Self.repost(200, of: note, by: Self.alice), Self.quote(300, of: note, by: Self.alice))
    try await list.deliver([repost, quote])
    #expect(list.post(repost)?.repostedPost != nil)
    #expect(list.post(quote)?.quotedPost != nil)
  }

  /// Read and judged before the mute ended, a batch arrives after the list judged the quoted post again.
  @Test func aBatchOfOlderRulesDoesNotMuteAgain() async throws {
    let note = Self.note(100, by: Self.bob)
    let list = try await List([note, Self.quote(200, of: note, by: Self.alice)], mutes: Self.rules(1))
    let late = Self.quote(300, of: note, by: Self.alice)
    list.store.add([late])
    let read = try await list.feed.judged([late])
    await list.setMutes(Self.rules(2, mutesBob: false))
    list.source.receive([late], context: read.context, muted: read.muted)
    list.tick()
    #expect(list.post(late)?.quotedPost != nil)
  }

  @Test func aMuteThatEndsWhileThePullJudgesIsPartOfThatPull() async throws {
    let events = [Self.note(300, by: Self.alice), Self.note(200, by: Self.bob), Self.note(100, by: Self.bob)]
    let list = try await List(events, mutes: Self.rules(1))
    let judge = list.source.mutes.judge
    list.source.mutes.judge = { [unowned list] request in
      let answer = await judge?(request)
      if request.rules.version == 2 { list.source.setMutes(Self.rules(3, mutesBob: false)) }
      return answer
    }
    list.atPull = Self.rules(2)
    await list.pull()
    #expect(list.posts == [300, 200, 100])
  }

  // MARK: The unread range

  /// The store's count leaves out Bob, a muted person, but reads no text: the posts muted for a word stop counting once
  /// the list left them out, or dimmed them.
  @Test func postsMutedForAWordStopCountingOnceTheyAreLoaded() async throws {
    let written = { (second: Int64, text: String) in
      Self.alice.sign(createdAt: second, kind: 1, tags: [], content: text)
    }
    let page = Int64(HomeStoreReads.pageLimit)
    let shown = (0..<page).map { written(2_000 + $0, $0 == 5 ? "eggs" : "note") }
    let below = [
      written(1_003, "spam"), written(1_002, "spam"), Self.note(1_001, by: Self.bob), written(1_000, "note"),
    ]
    let rules = { (version: Int, words: [String]) in
      let person = MuteItem(kind: .person, value: Self.bob.publicKey.hex)
      return MuteRules(
        [person] + words.map { MuteItem(kind: .word, value: $0) }, account: Self.me.publicKey, at: 0, version: version)
    }
    let ends = [shown.last, below.last].compactMap { $0 }.map { HomeOrder(createdAt: $0.createdAt, id: $0.id) }
    let saved = HomeSavedPosition(
      post: ends[0].id, offset: 0, marker: ends[0], unreadRange: HomeUnreadRange(upper: ends[0], lower: ends[1]))
    let list = try await List(shown + below, mutes: rules(1, ["spam"]), saved: saved)
    list.source.didRestore()
    await list.readAll()
    #expect(list.source.unread.rangeCount == Int(page) - 1 + 2)
    list.hold.distance = 0
    await list.readAll()
    try #require(list.posts.last == 1_000)
    #expect(list.source.unread.rangeCount == Int(page) - 1)
    await list.setMutes(rules(2, ["spam", "eggs"]))
    await list.readAll()
    #expect(list.source.unread.rangeCount == Int(page) - 2)
  }
}
