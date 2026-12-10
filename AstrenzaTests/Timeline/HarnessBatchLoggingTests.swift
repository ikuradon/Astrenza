import Testing
import TimelineSpikeKit

@testable import Astrenza

/// The app half of the late pan begin rule (decision 0002, gate tooling): the harness tells the probe about every
/// store batch, content-only ones included, so a late pan begin over a resolve never qualifies. The judge and the
/// strict checker read `ProbeSample.batchApplied`, which only the harness sets.
@MainActor
struct HarnessBatchLoggingTests {
  @Test func contentOnlyBatchIsLoggedAsApplied() throws {
    let configuration = TimelineSpikeConfiguration(
      implementation: .collection, seeds: [1], timeScale: 1, scenario: .full)
    let harness = TimelineSpikeHarness(configuration: configuration)
    let store = TimelineStore(seed: 1, eventCount: 200, timeScale: 1, resolvesEnabled: false)
    harness.show(store)
    store.tick(now: store.currentTime + 1.0 / 60)
    #expect(!harness.probe.pending.batchApplied, "a tick without a batch was logged as one")
    let author = try #require(store.rows.compactMap { store.event($0.id) }.first { $0.kind != .gap }?.author.id)
    // A mute dims rows in place: a batch that changes no layout and carries no tagged request.
    store.enqueue(.muteAuthor(authorID: author))
    store.tick(now: store.currentTime + 1.0 / 60)
    let pending = harness.probe.pending
    #expect(pending.batchApplied, "the content-only batch was not logged")
    #expect(!pending.layoutChanged && pending.requests.isEmpty, "the batch was not content-only: \(pending)")
  }
}
