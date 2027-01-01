import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import TimelineRows

@testable import TimelineSources

/// "Hide post" (docs/spec.md, "Mutes"): the row it was tapped on goes at once, and nothing brings the post back.
@MainActor @Suite(.hangCap)
struct HidePostTests {
  typealias Home = HomeMuteTests

  private func hiding(_ post: Event, version: Int = 1) -> MuteRules {
    MuteRules([MuteItem(kind: .post, value: post.id.hex)], account: Home.me.publicKey, at: 0, version: version)
  }

  /// The tapped row on screen goes in the next frame, as a removal of its own, and no relay or signer hears of it. A
  /// repost of it further down only dims, until the pull.
  @Test func theRowGoesAtOnceAndTheOthersAtThePull() async throws {
    let post = Home.note(300, by: Home.bob)
    let repost = Home.repost(200, of: post, by: Home.alice)
    let list = try await Home.List([post, repost, Home.note(100, by: Home.bob)])
    list.hold.onScreen = true
    list.atPull = hiding(post)
    list.source.perform(.hide(post.id, row: post.id))
    list.tick()
    #expect(list.posts == [200, 100])
    #expect(list.batches.last?.removedIDs == [HomeTimelineSource.rowID(post.id)])
    await list.setMutes(hiding(post))
    #expect(list.posts == [200, 100] && list.post(repost)?.mute == .dimmed && list.resized.isEmpty)
    #expect(list.pulls == 0)
    await list.pull()
    #expect(list.posts == [100])
    try await list.deliver([post])
    #expect(list.posts == [100])
  }

  /// A new post was read and judged before the tap, and what it brings along is the hidden one.
  @Test func whatWasReadBeforeTheTapDoesNotBringItBack() async throws {
    let post = Home.note(100, by: Home.bob)
    let list = try await Home.List([post, Home.note(50, by: Home.alice)])
    let quote = Home.quote(200, of: post, by: Home.alice)
    list.store.add([quote])
    let read = try await list.feed.judged([quote, post])
    list.atPull = hiding(post)
    list.source.perform(.hide(post.id, row: post.id))
    list.source.receive([quote, post], context: read.context, muted: read.muted)
    list.tick()
    await list.setMutes(hiding(post))
    list.tick()
    #expect(list.posts == [200, 50])
  }

  @Test func inAConversationItFoldsAndItsAnswersStay() async throws {
    let opened = Home.note(100, by: Home.alice)
    func answer(_ second: Int64, to parent: Event) -> Event {
      Home.note(second, by: Home.bob, [["e", opened.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]])
    }
    let hidden = answer(200, to: opened)
    let below = answer(300, to: hidden)
    let feed = PostThreadFeed(store: PostThreadSourceTests.SharedStore([opened, hidden, below]))
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    source.perform(.hide(hidden.id, row: hidden.id))
    #expect(source.post(hidden.id)?.mute == .collapsed)
    source.setMutes(hiding(hidden))
    source.take(try await feed.read(opened.postName, mutes: source.mutes))
    #expect(source.thread?.replies.map(\.id) == [hidden.id, below.id])
    #expect(source.post(hidden.id)?.mute == .collapsed && source.post(below.id)?.mute == HomeMute.none)
  }

  @Test func itLeavesASearch() async throws {
    let posts = [Home.note(200, by: Home.bob), Home.note(100, by: Home.bob)]
    let source = SearchSource()
    func page(_ rules: MuteRules) -> HomeStorePage {
      var page = HomeStorePage(events: posts, context: [], cut: false)
      page.muted = rules.verdict(on: posts)
      return page
    }
    source.append(stored: page(.none))
    source.perform(.hide(posts[0].id, row: posts[0].id))
    source.setMutes(hiding(posts[0]))
    #expect(source.stored == [posts[1].id])
    source.append(found: page(source.mutes))
    #expect(source.stored == [posts[1].id] && source.found.isEmpty)
  }

  private func article(_ second: Int64) -> Event {
    Home.bob.sign(createdAt: second, kind: PostKinds.article, tags: [["d", "a"], ["title", "A title"]], content: "")
  }

  /// An article is hidden whatever its author changes of it: the card of a post that quotes it goes on saying "Muted".
  @Test func anArticleStaysHiddenInItsNextVersion() async throws {
    let (first, next) = (article(100), article(300))
    let address = try #require(first.articleAddress?.description)
    let quote = Home.note(200, by: Home.alice, [["q", address]])
    let rules = MuteRules(
      [MuteItem(kind: .post, value: address)], account: Home.me.publicKey, at: 0, version: 1)
    let list = try await Home.List([first, quote], mutes: rules)
    #expect(list.post(quote)?.card?.state == .muted)
    try await list.deliver([next])
    #expect(list.post(quote)?.card?.state == .muted && list.post(quote)?.quotedPost == nil)
  }

  /// Hidden by its address while a card draws a later version than the post names: the card dims, and the pull empties it.
  @Test func anArticleHiddenAfterItWasChangedLeavesTheCardThatShowsIt() async throws {
    let (first, next) = (article(100), article(300))
    let address = try #require(first.articleAddress?.description)
    let quote = Home.note(200, by: Home.alice, [["q", address]])
    let list = try await Home.List([first, quote])
    try await list.deliver([next])
    #expect(list.post(quote)?.quotedPost?.id == next.id && list.post(quote)?.card?.isDimmed == false)
    await list.setMutes(
      MuteRules([MuteItem(kind: .post, value: address)], account: Home.me.publicKey, at: 0, version: 1))
    #expect(list.post(quote)?.card?.isDimmed == true)
    await list.pull()
    #expect(list.post(quote)?.card?.state == .muted && list.post(quote)?.quotedPost == nil)
  }
}
