import NostrKit
import RelayCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// How a pull in Messages ends (docs/spec.md, "A pull").
extension MessagesModelTests {
  /// A pull brings what came and says nothing more; one that brings nothing says so, and one that nobody can answer.
  @Test func aPullSaysWhatCameOfIt() async throws {
    let world = try World(waitsForAll: true)
    follow(world.alice, in: world)
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    await world.model.pull()
    #expect(world.model.pulls.said == .nothingNew)
    await World.holds([try await world.wrap("hello", from: world.alice, sent: -20)], sync, on: World.inbox)
    world.pass(30)
    await world.model.pull()
    #expect(world.texts == ["hello"] && world.model.pulls.said == nil)
    for relay in [World.inbox, World.reads, World.writes] { await sync.setInbox(relay) { $0.isDown = true } }
    world.pass(30)
    await world.model.pull()
    #expect(world.model.pulls.said == .noAnswer)
    await sync.publish { $0.paused = .networkPathDown }
    await eventually { world.session.state.paused == .networkPathDown }
    await world.model.pull()
    #expect(world.model.pulls.said == .noNetwork)
  }

  /// Whom other apps mute meanwhile, and where they had messages sent.
  @Test func aPullAsksForTheAccountsListsAgain() async throws {
    let world = try World()
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(await sync.muteListQueries.isEmpty)
    await world.model.pull()
    await eventually { await sync.muteListQueries.first?.kinds.contains(RelayLists.messageRelayKind) == true }
  }
}
