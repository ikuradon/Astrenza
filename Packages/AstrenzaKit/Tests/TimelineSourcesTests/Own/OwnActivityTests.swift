import NostrKit
import NostrTestSupport
import Observation
import StoreCore
import Testing

@testable import TimelineSources

/// What the action buttons show of the account's own reactions and reposts (spec W3, W4).
struct OwnActivityTests {
  typealias Fix = HomeFixtures
  let me = Fix.key(1)
  let bob = Fix.key(2)
  let post = Fix.event(Fix.key(2), 100)
  let root = Fix.event(Fix.key(3), 90)

  private func reaction(_ second: Int64, content: String = "+", to targets: [EventID]? = nil) -> Event {
    Fix.event(me, second, kind: 7, tags: (targets ?? [post.id]).map { ["e", $0.hex] }, content: content)
  }

  private func repost(_ second: Int64, kind: Int = 6) -> Event {
    Fix.event(me, second, kind: kind, tags: [["e", post.id.hex], ["k", "30023"]])
  }

  @Test func aReactionFillsTheHeartOfTheLastPostItNames() {
    var activity = OwnActivity(account: me)
    let liked = reaction(200, to: [root.id, post.id])
    #expect(activity.apply([liked]) == [post.id])
    #expect(activity.emoji(on: post.id) == [.heart] && activity.emoji(on: root.id).isEmpty)
    #expect(activity.events(for: .repost, on: post.id).isEmpty)
    #expect(activity.events(for: .reaction(.heart), on: post.id) == [liked.id])
  }

  /// The heart is one emoji among others: each is taken back alone.
  @Test func everyEmojiIsAMarkOfItsOwn() throws {
    let hug = try #require(ReactionEmoji("\u{1F917}"))
    var activity = OwnActivity(account: me)
    let (heart, red, other) = (
      reaction(200), reaction(201, content: "\u{2764}\u{FE0F}"), reaction(202, content: hug.content)
    )
    activity.apply([other, red, heart, reaction(203, content: "-")])
    #expect(activity.emoji(on: post.id) == [.heart, hug])
    #expect(Set(activity.events(for: .reaction(.heart), on: post.id)) == [heart.id, red.id])
    #expect(activity.events(for: .reaction(hug), on: post.id) == [other.id])
    #expect(activity.lastEmoji(5) == [hug])
    activity.apply([Fix.deletion(me, 300, of: [other.id])])
    #expect(activity.emoji(on: post.id) == [.heart])
  }

  @Test(arguments: [6, 16])
  func aRepostOfEitherKindShowsAsDone(kind: Int) {
    var activity = OwnActivity(account: me)
    let shared = repost(200, kind: kind)
    activity.apply([shared])
    #expect(activity.events(for: .repost, on: post.id) == [shared.id] && activity.emoji(on: post.id).isEmpty)
  }

  @Test func onlyTheAccountsEventsCount() {
    var activity = OwnActivity(account: me)
    let mine = reaction(200)
    let theirs = Fix.event(bob, 201, kind: 7, tags: [["e", root.id.hex]], content: "+")
    #expect(activity.apply([mine, theirs, Fix.deletion(bob, 300, of: [mine.id])]) == [post.id])
    #expect(activity.emoji(on: post.id) == [.heart] && activity.emoji(on: root.id).isEmpty)
  }

  /// A deletion takes back what it names, also when it is stored first; a reaction made again fills the heart again.
  @Test(arguments: [false, true])
  func aDeletionTakesTheReactionBack(deletionFirst: Bool) {
    var activity = OwnActivity(account: me)
    let liked = reaction(200)
    let shared = repost(201)
    let deletion = Fix.deletion(me, 300, of: [liked.id])
    for event in deletionFirst ? [deletion, liked, shared] : [liked, shared, deletion] { activity.apply([event]) }
    #expect(activity.emoji(on: post.id).isEmpty && activity.events(for: .repost, on: post.id) == [shared.id])
    let again = reaction(400)
    activity.apply([again])
    #expect(activity.events(for: .reaction(.heart), on: post.id) == [again.id])
  }

  /// The newest list says what is pinned. One that no relay took and that was discarded does not count, and the one before
  /// it does again once a relay brings it.
  @Test func theNewestListSaysWhatIsPinned() {
    var activity = OwnActivity(account: me)
    let old = Fix.event(me, 100, kind: 10_001, tags: [["e", root.id.hex]])
    let new = Fix.event(me, 200, kind: 10_001, tags: [["e", root.id.hex], ["e", post.id.hex]])
    activity.apply([new, old, Fix.event(bob, 300, kind: 10_001)])
    #expect(activity.pins == [root.id, post.id])
    activity.apply([Fix.deletion(me, 300, of: [new.id])])
    #expect(activity.pins.isEmpty)
    activity.apply([old])
    #expect(activity.pins == [root.id])
  }

  /// Another client may have reacted a second time: one deletion has to name both.
  @Test func theHeartStaysUntilEveryReactionIsTakenBack() {
    var activity = OwnActivity(account: me)
    let both = [reaction(200), reaction(201)]
    activity.apply(both)
    #expect(Set(activity.events(for: .reaction(.heart), on: post.id)) == Set(both.map(\.id)))
    activity.apply([Fix.deletion(me, 300, of: [both[0].id])])
    #expect(activity.emoji(on: post.id) == [.heart])
    activity.apply([Fix.deletion(me, 301, of: [both[1].id])])
    #expect(activity.emoji(on: post.id).isEmpty)
  }
}

/// The observable holder the action bars read.
@MainActor @Suite(.hangCap)
struct OwnActivityModelTests {
  typealias Fix = HomeFixtures
  let me = Fix.key(1)

  private func like(_ post: Event, _ second: Int64) -> Event {
    Fix.event(me, second, kind: 7, tags: [["e", post.id.hex]], content: "+")
  }

  /// Hundreds of rows read their post's answer: one tap may draw one of them again.
  @Test func aReactionIsSeenByTheReadersOfItsPostOnly() {
    let model = OwnActivityModel(account: me)
    let posts = (0..<300).map { Fix.event(Fix.key(2), Int64($0)) }
    let drawn = Drawn()
    for post in posts {
      withObservationTracking {
        _ = model.isReacted(post.id)
        _ = model.isReposted(post.id)
      } onChange: {
        MainActor.assumeIsolated { drawn.posts.append(post.id) }
      }
    }
    model.apply([like(posts[7], 1_000)])
    #expect(drawn.posts == [posts[7].id])
    #expect(model.isReacted(posts[7].id) && !model.isReacted(posts[8].id))
    #expect(!model.isReposted(posts[7].id))
  }

  /// The heart fills at the tap, before anything is signed, and is empty again when the tap failed.
  @Test func aTapShowsAtOnceAndAFailureTakesItBack() {
    let model = OwnActivityModel(account: me)
    let post = Fix.event(Fix.key(2), 100)
    #expect(!model.isReacted(post.id))
    model.expect(.reaction(.heart), true, on: post.id)
    // Another batch of the account's events meanwhile says nothing about the tap.
    model.apply([Fix.event(me, 150, kind: 6, tags: [["e", post.id.hex]])])
    #expect(model.isReacted(post.id) && model.isReposted(post.id))
    model.settle(.reaction(.heart), on: post.id)
    #expect(!model.isReacted(post.id) && model.isReposted(post.id))
  }

  /// A tap shows at once. The newest list, which another device may have changed meanwhile, says it once it is settled.
  @Test func aBookmarkShowsFromTheTapOn() {
    let model = OwnActivityModel(account: me)
    let (one, two) = (Fix.event(me, 1, content: "one"), Fix.event(me, 2, content: "two"))
    model.apply([Fix.event(me, 100, kind: 10_003, tags: [["e", one.id.hex]])])
    model.expectBookmark(.id(two.id), true)
    model.expectBookmark(.id(one.id), false)
    #expect(model.bookmarks == [.id(two.id)])
    model.apply([Fix.event(me, 200, kind: 10_003, tags: [["e", one.id.hex], ["e", two.id.hex]])])
    model.settleBookmarks([.id(one.id), .id(two.id)])
    #expect(model.bookmarks == [.id(one.id), .id(two.id)])
  }

  /// Two taps on one post at a time, each shown until its own end.
  @Test func tapsOnTwoEmojiOfOnePostAreApart() throws {
    let hug = try #require(ReactionEmoji("\u{1F917}"))
    let model = OwnActivityModel(account: me)
    let post = Fix.event(Fix.key(2), 100)
    model.apply([like(post, 200)])
    model.expect(.reaction(.heart), false, on: post.id)
    model.expect(.reaction(hug), true, on: post.id)
    #expect(model.emoji(on: post.id) == [hug] && !model.isReacted(post.id))
    model.settle(.reaction(.heart), on: post.id)
    #expect(model.emoji(on: post.id) == [.heart, hug])
    model.settle(.reaction(hug), on: post.id)
    #expect(model.emoji(on: post.id) == [.heart])
  }

  /// The profile's button follows the newest list, whichever order the lists come in.
  @Test func theNewestFollowListCounts() {
    let model = OwnActivityModel(account: me)
    let old = Fix.event(me, 100, kind: 3, tags: [["p", Fix.key(2).hex]])
    let new = Fix.event(me, 200, kind: 3, tags: [["p", Fix.key(3).hex]])
    model.apply([new])
    model.apply([old, Fix.event(Fix.key(2), 300, kind: 3, tags: [["p", Fix.key(4).hex]])])
    #expect(model.follows == [Fix.key(3)])
  }

  /// What the store holds, what is stored while it is read, and what is stored later; a tap applied before the read
  /// ended stays.
  @Test func itReadsTheStoreAndFollowsWhatIsStored() async throws {
    let signer = TestSigner(label: "own-activity-me")
    let posts = (0..<5).map { Fix.event(Fix.key(2), Int64($0)) }
    let likes = posts.map { signer.sign(createdAt: 1_000, kind: 7, tags: [["e", $0.id.hex]], content: "+") }
    let back = signer.sign(createdAt: 2_000, kind: 5, tags: [["e", likes[1].id.hex]], content: "")
    var store = InMemoryStore()
    _ = store.insert(likes[0...1].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let model = OwnActivityModel(account: signer.publicKey)
    #expect(!model.isReacted(posts[0].id))
    model.apply([likes[4]])
    let (events, feed) = AsyncStream.makeStream(of: [Event].self)
    feed.yield([likes[2]])
    let following = Task { [store] in await model.follow(store: store, events: events) }
    feed.yield([])
    feed.yield([back, likes[3]])
    feed.finish()
    await following.value
    #expect(posts.map { model.isReacted($0.id) } == [true, false, true, true, true])
  }

  @MainActor
  final class Drawn {
    var posts: [EventID] = []
  }
}
