import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// What a pull in Mentions came to (docs/spec.md, "A pull").
extension MentionsTimelineModelTests {
  @Test func aPullSaysWhenItBroughtNothing() async throws {
    let world = try World()
    let held = World.mention(World.ago(60), by: world.alice, of: world.me)
    let (model, sync) = try await world.launch()
    await World.holds([held], sync)
    let task = await world.running(model, sync)
    defer { task.cancel() }
    await eventually { world.rows(model) == [held.createdAt] }
    world.pass(30)
    await world.pull(model)
    #expect(world.rows(model) == [held.createdAt])
    #expect(model.source?.pulls?.said == .nothingNew)
  }
}
