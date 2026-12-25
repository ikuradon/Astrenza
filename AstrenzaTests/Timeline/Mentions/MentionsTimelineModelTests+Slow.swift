import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A relay that needs long, and nobody pulled (docs/spec.md, "Mentions").
extension MentionsTimelineModelTests {
  /// A relay that needs long for the older entries is not silent: the end of the list waits for it.
  @Test func theEndWaitsForARelayThatIsStillSending() async throws {
    let world = try World()
    // Whatever a list waits for a relay is over at once.
    world.backend.pullWait = { _ in }
    let old = World.mention(World.ago(5 * Self.day), by: world.alice, of: world.me)
    let (model, sync) = try await world.launch()
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await sync.setInbox(World.relays[0]) { ($0.posts, $0.isSlow) = ([old], true) }
    await sync.setAnswersPulls(true)
    async let loaded: Void = world.loadOlder(model)
    await eventually { await sync.heldQueryCount == 1 }
    await sync.setInbox(World.relays[0]) { $0.isSlow = false }
    await sync.finishQueries()
    await loaded
    #expect(model.source?.profile?.end == .more)
    #expect(world.rows(model) == [old.createdAt])
  }
}
