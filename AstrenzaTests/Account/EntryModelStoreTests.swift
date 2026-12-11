import NostrKit
import Sync
import Testing

@testable import Astrenza

/// What a lookup leaves on the device: a store kept only for a confirmed account.
@MainActor @Suite(.hangCap)
struct EntryModelStoreTests {
  let backend = FakeBackend()

  func model() -> EntryModel { EntryModel(backend: backend) { _ in } }

  @Test func editingTheEntryStopsTheDiscoveryAndDiscardsItsStore() async throws {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    model.text = "other@example.com"
    await eventually { backend.discarded == [FixtureData.account] }
    #expect(await sync.count("stop") == 1)
  }

  @Test func aConfirmedAccountKeepsItsStore() async throws {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    await sync.finishDiscovery()
    await eventually { if case .found = model.status { true } else { false } }
    await model.confirm()
    model.text = "other@example.com"
    // A new lookup waits until every store the edit dropped is gone, so none can be discarded after it.
    await model.lookUp()
    #expect(backend.events == ["make", "make"])
    #expect(backend.discarded.isEmpty)
  }

  @Test func aNewLookupOfTheSameAccountWaitsUntilTheEarlierStoreIsGone() async {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    model.text = "other@example.com"
    model.text = "reader@example.com"
    await model.lookUp()
    #expect(backend.events == ["make", "discard", "make"])
    #expect(model.status == .discovering(nil))
  }

  @Test func aSessionThatCannotBeMadeDiscardsTheStore() async {
    backend.failMakingSync = true
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    #expect(model.status == .failed(.storeUnavailable))
    #expect(backend.discarded == [FixtureData.account])
  }
}
