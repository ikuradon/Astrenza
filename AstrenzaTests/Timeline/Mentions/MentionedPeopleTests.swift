import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The people in a row of Mentions while the model runs, and the list of them all (docs/spec.md, "Mentions").
@MainActor @Suite(.hangCap)
struct MentionedPeopleTests {
  typealias World = MentionsHarness

  private static func reaction(_ content: String, to post: Event, by person: TestSigner, _ seconds: Int64) -> Event {
    person.sign(
      createdAt: World.ago(seconds), kind: 7, tags: [["e", post.id.hex], ["p", post.pubkey.hex]], content: content)
  }

  /// It opens with whom the store has, at the emoji tapped, and the relays are asked for the others, not for the
  /// conversation. Once closed, nothing of it runs.
  @Test func aRowOpensTheListOfEverybody() async throws {
    let world = try World()
    let post = world.me.sign(createdAt: World.ago(9_000), kind: 1, content: "my post")
    world.store.add([
      post, Self.reaction("🎉", to: post, by: world.alice, 60), Self.reaction("+", to: post, by: world.bob, 90),
    ])
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model) == [World.ago(60)] }
    let list = try #require(model.source)
    let row = try #require(list.post(list.rowIDs[0]))
    #expect(row.crowd?.count == 2)

    TimelineRowActions(perform: { list.perform($0) }, openAuthor: { _ in Issue.record("one person") }).openPeople(
      of: row)
    let writer = world.session.writer
    await eventually { writer.reacting != nil }
    let sheet = try #require(writer.reacting)
    #expect(sheet.source === model.people?.source && sheet.post == post.id)
    let party = try #require(ReactionEmoji("🎉"))
    #expect(sheet.part == .reaction(party))
    #expect(sheet.source.reactions.people(of: .reaction(.heart), on: post.id) == [world.bob.publicKey])
    await eventually { await sync.queries.contains { $0.spec.kinds == PostReactions.kinds } }
    #expect(await !sync.queries.contains { $0.spec.kinds == [1] && $0.spec.tags["e"] != nil })

    writer.reacting = nil
    model.peopleClosed()
    #expect(model.people == nil)
  }

  /// Whoever the relays bring while the tab shows, as after coming back from a post, joins the row on the screen in the
  /// lines it has; a pull gives it the line for several.
  @Test func aLookLeavesTheRowOnTheScreenInItsLines() async throws {
    let world = try World()
    let post = world.me.sign(createdAt: World.ago(9_000), kind: 1, content: "my post")
    let first = Self.reaction("+", to: post, by: world.alice, 90)
    world.store.add([post, first])
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    let list = try #require(model.source)
    let hold = FakeHold()
    hold.onScreen = true
    list.growthHold = hold
    func crowd() -> HomeActivityCrowd? {
      _ = world.rows(model)
      guard case .post(let row) = list.rows.first?.content else { return nil }
      return row.crowd
    }
    #expect(crowd()?.count == 1)
    await World.holds([first, Self.reaction("🎉", to: post, by: world.bob, 60)], sync)
    model.appeared(back: true)
    await world.settled(model, sync, questions: 2)
    await eventually { crowd()?.count == 2 }
    #expect(crowd()?.isSeveral == false)
    await world.pull(model)
    await eventually { crowd()?.isSeveral == true }
    model.disappeared()
    withExtendedLifetime(hold) {}
  }
}
