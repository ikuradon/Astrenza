import NostrKit
import Sync
import Testing

@testable import Astrenza

/// Lookups that overlap: only the latest one for the entry on screen decides what the screen shows.
@MainActor @Suite(.hangCap)
struct EntryModelLookupTests {
  let backend = FakeBackend()

  func model() -> EntryModel { EntryModel(backend: backend) { _ in } }

  @Test func anEarlierLookupThatFailsLateDoesNotReplaceTheLatestOne() async {
    backend.holdLookups = true
    backend.nip05.answer = .failure(.timedOut)
    let model = model()
    model.text = "reader@example.com"
    let first = Task { await model.lookUp() }
    await eventually { backend.heldLookupCount == 1 }
    model.text = "other@example.com"
    model.text = "reader@example.com"
    backend.nip05.answer = .success(FixtureData.account)
    let second = Task { await model.lookUp() }
    await eventually { backend.heldLookupCount == 2 }

    backend.releaseLookup()
    await first.value
    #expect(model.status == .resolving)
    backend.releaseLookup()
    await second.value
    #expect(model.status == .discovering(nil))
    #expect(backend.syncs.count == 1)
  }

  @Test func anEarlierLookupThatAnswersLateStartsNoDiscovery() async {
    backend.holdLookups = true
    let model = model()
    model.text = "reader@example.com"
    let first = Task { await model.lookUp() }
    await eventually { backend.heldLookupCount == 1 }
    model.text = "reader@example.com "
    model.text = "reader@example.com"
    let second = Task { await model.lookUp() }
    await eventually { backend.heldLookupCount == 2 }

    backend.releaseLookup()
    await first.value
    #expect(model.status == .resolving)
    #expect(backend.syncs.isEmpty)
    backend.releaseLookup()
    await second.value
    #expect(model.status == .discovering(nil))
    #expect(backend.syncs.count == 1)
  }
}
