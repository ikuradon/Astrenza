import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// What the user chooses for Mentions while it runs (docs/spec.md, "Mentions"): nothing unread is lost by it, and the place
/// stays.
@MainActor @Suite(.hangCap)
struct MentionsChoiceTests {
  typealias World = MentionsHarness

  private static func liked(_ post: Event, _ second: Int64, by author: TestSigner, of me: TestSigner) -> Event {
    author.sign(createdAt: second, kind: 7, tags: [["e", post.id.hex], ["p", me.publicKey.hex]], content: "+")
  }

  /// A world that was read a day ago: the account's post, and since then a reply, a like, a reply and a like.
  private func world() throws -> (World, new: [Event]) {
    let world = try World(marks: MentionMarks(seen: .above(second: World.ago(World.day))))
    let mine = world.me.sign(createdAt: World.ago(2 * World.day), kind: 1, tags: [], content: "mine")
    let new = [
      World.mention(World.ago(60), by: world.alice, of: world.me),
      Self.liked(mine, World.ago(70), by: world.bob, of: world.me),
      World.mention(World.ago(80), by: world.bob, of: world.me),
      Self.liked(mine, World.ago(90), by: world.alice, of: world.me),
    ]
    world.store.add([mine] + new)
    return (world, new)
  }

  /// With "@" the badge counts the replies alone. Seen there, they are seen in both, and the likes are as new as before.
  @Test func theSwitchLosesNothingUnreadAndKeepsThePlace() async throws {
    let (world, new) = try world()
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { model.badge == "4" }
    #expect(world.rows(model) == new.map(\.createdAt))

    // The reader is at the second reply.
    let (all, placement) = (try #require(model.source), TopInView())
    all.rowPlacement = placement
    all.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(new[2].id), offset: 0)
    model.choose(MentionsChoice(shown: .written))
    await eventually { model.source !== all && model.badge == "2" }
    let written = try #require(model.source)
    #expect(written.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(new[2].id), offset: 0))
    #expect(written.pendingRestoreHolds && !written.opensAtNewest)
    #expect(world.rows(model) == [new[0], new[2]].map(\.createdAt))

    written.rowPlacement = placement
    written.didRestore()
    model.appeared()
    written.jumpToNewest()
    await eventually {
      _ = world.rows(model)
      return model.badge == nil
    }
    model.disappeared()
    model.choose(MentionsChoice(shown: .everything, grouping: .byPost))
    await eventually { model.source !== written && model.badge == "2" }
    #expect(world.rows(model) == [new[0], new[1], new[2]].map(\.createdAt), "the likes are one row")
    await eventually { world.saved.choice == MentionsChoice(shown: .everything, grouping: .byPost) }
  }

  /// What comes while the list is made anew is in it.
  @Test func whatComesDuringTheSwitchIsInTheNewList() async throws {
    let (world, new) = try world()
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    defer { world.store.setHolding(false) }
    await eventually { model.badge == "4" }
    let all = model.source
    world.store.setHolding(true)
    model.choose(MentionsChoice(shown: .written))
    await eventually { model.meanwhile != nil }
    // Not among what the store is asked for: only the batch brings it.
    let late = World.mention(World.ago(50), by: world.bob, of: world.me)
    await sync.store([late])
    await eventually { model.meanwhile?.isEmpty == false }
    world.store.setHolding(false)
    await eventually { model.source !== all && world.rows(model) == [late, new[0], new[2]].map(\.createdAt) }
  }

  /// What was not listed may begin further down than the list went: the relays are asked for it down to there.
  @Test func whatWasLeftOutForLongIsAskedFor() async throws {
    let seen = MentionsSeen.above(second: World.ago(30 * World.day))
      .seeing(.above(second: World.ago(60)), of: MentionsShown.written.kinds)
    let world = try World(marks: MentionMarks(seen: seen, choice: MentionsChoice(shown: .written)))
    let mine = world.me.sign(createdAt: World.ago(40 * World.day), kind: 1, tags: [], content: "mine")
    world.store.add([mine])
    let (model, sync) = try await world.launch()
    let like = Self.liked(mine, World.ago(20 * World.day), by: world.alice, of: world.me)
    await World.holds([like], sync)
    let task = await world.running(model, sync)
    defer { task.cancel() }
    #expect(model.badge == nil && world.rows(model) == [])
    model.choose(MentionsChoice())
    await eventually { model.badge == "1" && world.rows(model) == [like.createdAt] }
  }
}
