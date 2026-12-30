import NostrKit
import Synchronization
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A pull in Search (docs/spec.md, "Search and hashtags").
extension SearchModelTests {
  /// It searches again where the words were searched for: on this device alone, until the relays were asked for them.
  @Test func aPullSearchesAgainForTheSameWords() async throws {
    let first = note(100, "a long walk")
    let run = try await running([first])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    let store = try #require(backend.timelineStore as? RecordingStore)
    model.text = "walk"
    await eventually { !model.isReading }
    await model.pull()
    #expect(model.pulls.said == .nothingNew)
    let second = note(200, "Walk home")
    store.add([second])
    await model.pull()
    #expect(model.source.stored == [second.id, first.id] && model.pulls.said == nil)
    #expect(await sync.queries.isEmpty, "a pull handed the words to a relay")

    let finds = [note(50, "walk one", by: bob), note(60, "walk two", by: bob)]
    await sync.setSearchFinds([[finds[0]]])
    model.submit()
    await eventually { model.source.found == [finds[0].id] }
    await sync.setSearchFinds([[finds[1]]])
    await model.pull()
    #expect(model.source.stored == [second.id, first.id])
    #expect(model.source.found == [finds[1].id, finds[0].id], "what a relay found before is gone")
    #expect(await sync.queries.map(\.spec.relays) == [[searching], [searching]])
  }

  /// This device answers at once, also without a network: the planet still turns before it leaves.
  @Test(arguments: [false, true]) func aPullOfThisDeviceAloneGoesOnUntilThePlanetTurned(isOffline: Bool) async throws {
    let turned = Mutex(false)
    backend.pullWait = {
      guard $0 == PullRule.Times.least else { return await PullHost.sleep(.seconds(36_000)) }
      await PullHost.sleep(.milliseconds(100))
      turned.withLock { $0 = true }
    }
    let run = try await running([note(100, "a long walk")])
    defer { run.task.cancel() }
    let model = run.model
    if isOffline {
      await run.sync.publish { $0.paused = .networkPathDown }
      await eventually { model.session.state.paused == .networkPathDown }
    }
    model.text = "walk"
    await eventually { !model.isReading }
    await model.pull()
    #expect(turned.withLock { $0 } && model.pulls.said == .nothingNew)
  }

  /// Without a network the pull leaves what is listed, and says why.
  @Test func aPullWithoutANetworkKeepsWhatIsListed() async throws {
    let run = try await running([])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    let find = note(50, "walk one", by: bob)
    await sync.setSearchFinds([[find]])
    model.text = "walk"
    model.submit()
    await eventually { if case .ended = model.asking { true } else { false } }
    await sync.publish { $0.paused = .networkPathDown }
    await eventually { model.session.state.paused == .networkPathDown }
    await model.pull()
    #expect(model.source.found == [find.id] && model.pulls.said == .noNetwork)
    #expect(await sync.queries.count == 1)
  }

  /// Whom other apps mute meanwhile counts here too.
  @Test func aPullAsksForTheMuteListAgain() async throws {
    let run = try await running([note(100, "a long walk")])
    defer { run.task.cancel() }
    run.model.text = "walk"
    await eventually { !run.model.isReading }
    #expect(await run.sync.muteListQueries.isEmpty)
    await run.model.pull()
    await eventually { await run.sync.muteListQueries.count == 1 }
  }
}
