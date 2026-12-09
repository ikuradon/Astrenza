import Sync
import Testing

@testable import Astrenza

@MainActor
struct SettingsModelTests {
  let backend = FakeBackend()

  func model() async throws -> SettingsModel {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    return SettingsModel(session: session)
  }

  @Test func theDraftStartsAsTheSavedSettingsAndNeedsAChangeToSave() async throws {
    let model = try await model()
    #expect(model.draft == SyncSettings())
    #expect(!model.hasChanges)
    #expect(!model.canSave)
    model.draft.outboxBudget = 16
    #expect(model.canSave)
  }

  @Test func problemsShowAsTheDraftIsEditedAndBlockSaving() async throws {
    let model = try await model()
    model.draft.mobileDataBudget = model.draft.outboxBudget + 1
    #expect(model.problems == [SyncSettings.Problem.budgetsOutOfOrder.description])
    #expect(!model.canSave)
    await model.save()
    #expect(backend.saved.isEmpty)
  }

  @Test func bootstrapRelaysAreAddedTrimmedRemovedAndValidated() async throws {
    let model = try await model()
    model.draft.bootstrapRelays = []
    #expect(model.problems == [SyncSettings.Problem.noBootstrapRelays.description])
    model.newRelay = "  wss://relay.example.com "
    model.addRelay()
    #expect(model.draft.bootstrapRelays == ["wss://relay.example.com"])
    #expect(model.newRelay.isEmpty)
    #expect(model.problems.isEmpty)
    model.newRelay = "https://relay.example.com"
    model.addRelay()
    #expect(model.problems == [SyncSettings.Problem.unusableRelay("https://relay.example.com").description])
    model.removeRelays(at: [1])
    #expect(model.problems.isEmpty)
    model.newRelay = "   "
    model.addRelay()
    #expect(model.draft.bootstrapRelays.count == 1)
    model.restoreDefaultRelays()
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays)
  }

  @Test func savingAppliesTheDraftToTheSession() async throws {
    let model = try await model()
    model.draft.mode = .ownRelays
    await model.save()
    #expect(backend.saved[FixtureData.account]?.mode == .ownRelays)
    #expect(model.session.settings.mode == .ownRelays)
    #expect(!model.hasChanges)
    #expect(backend.syncs.count == 2)
  }

  @Test func aFailedSaveIsShownAndRevertDropsTheDraft() async throws {
    let model = try await model()
    backend.failSaving = true
    model.draft.outboxBudget = 10
    await model.save()
    #expect(model.saveError != nil)
    model.revert()
    #expect(model.draft == SyncSettings())
    #expect(model.saveError == nil)
  }
}
