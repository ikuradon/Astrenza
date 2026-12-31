import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza

/// A relay URL on a host the relay rule refuses, made at run time: the fixture scrub allows only example hosts and the
/// bootstrap relays in the source.
private func refused(_ host: String) -> String { "wss://" + host }

/// What the model spoke to VoiceOver.
@MainActor
final class Announcements {
  var texts: [String] = []
}

@MainActor
struct SettingsModelTests {
  let backend = FakeBackend()

  let announced = Announcements()

  func model() async throws -> SettingsModel {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    return SettingsModel(session: session) { [announced] in announced.texts.append($0) }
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
    #expect(model.saveHint == nil)
    model.draft.mobileDataBudget = model.draft.outboxBudget + 1
    #expect(model.problems == [SyncSettings.Problem.budgetsOutOfOrder.message])
    #expect(!model.canSave)
    #expect(model.saveHint == "Cannot save yet. The mobile data budget must not exceed the relay budget.")
    await model.save()
    #expect(backend.saved.isEmpty)
  }

  @Test func theDefaultsAreTheSettingsOfR10AndS1() {
    #expect(!SettingsModel.defaults.limitsRelays)
    #expect(SettingsModel.defaults.outboxBudget == 20)
    #expect(SettingsModel.defaults.mobileDataBudget == 8)
    #expect(SettingsModel.defaults.mobileDataMode == .automatic)
    #expect(SettingsModel.defaults.mode == .outbox)
    #expect(SettingsModel.defaults.bootstrapRelays == BootstrapRelays.defaults.map(\.string))
  }

  /// Every value a budget stepper offers is one the save takes, with the other budget as it is.
  @Test func theBudgetSteppersOfferOnlyValuesTheSaveTakes() async throws {
    let model = try await model()
    #expect(model.outboxBudgetRange == 8...60)
    #expect(model.mobileDataBudgetRange == 1...20)
    for budget in model.outboxBudgetRange {
      var draft = model.draft
      draft.outboxBudget = budget
      #expect(draft.problems.isEmpty, "relay budget \(budget)")
    }
    for budget in model.mobileDataBudgetRange {
      var draft = model.draft
      draft.mobileDataBudget = budget
      #expect(draft.problems.isEmpty, "mobile data budget \(budget)")
    }
    model.draft.outboxBudget = 8
    #expect(model.mobileDataBudgetRange == 1...8)
    model.draft.mobileDataBudget = 3
    #expect(model.outboxBudgetRange == 3...60)
    // Settings out of order (saved by an older rule) still give ranges a stepper can take.
    model.draft.mobileDataBudget = 70
    #expect(model.outboxBudgetRange == 60...60)
    model.draft.outboxBudget = 0
    #expect(model.mobileDataBudgetRange == 1...1)
  }

  @Test func bootstrapRelaysAreAddedTrimmedRemovedAndRestored() async throws {
    let model = try await model()
    model.newRelay = "  wss://relay.example.com "
    model.addRelay()
    #expect(announced.texts.isEmpty)
    #expect(model.draft.bootstrapRelays.last == "wss://relay.example.com")
    #expect(model.newRelay.isEmpty)
    #expect(model.relayRefusal == nil)
    #expect(model.problems.isEmpty)
    model.newRelay = "   "
    model.addRelay()
    #expect(model.draft.bootstrapRelays.count == 9)
    model.removeRelay(at: 8)
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays)
    model.removeRelay(at: 0)
    model.removeRelay(at: 0)
    #expect(model.draft.bootstrapRelays == Array(SyncSettings().bootstrapRelays.dropFirst(2)))
    model.restoreDefaultRelays()
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays)
    #expect(!model.hasChanges)
  }

  /// An entry the save's relay rule refuses is not added: it stays in the field and the reason names it.
  @Test(arguments: [
    "https://relay.example.com", "ws://relay.example.com", refused("192.0.2.1"), refused("localhost"),
    refused("relay.local"), "wss://relay.example.com:0", "relay.example.com", "wss://relay.example.com/%00",
  ])
  func anUnusableRelayIsRefusedWithTheReason(_ entry: String) async throws {
    let model = try await model()
    model.newRelay = entry
    model.addRelay()
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays)
    #expect(model.newRelay == entry)
    let refusal = try #require(model.relayRefusal)
    #expect(announced.texts == [refusal])
    #expect(refusal.contains(entry))
    #expect(refusal.contains("not a usable relay"))
    #expect(model.problems.isEmpty)
    await model.save()
    #expect(backend.saved[FixtureData.account] == nil && model.newRelay == entry)
  }

  /// The route rule's sameness: the case of the scheme and the host, trailing slashes, surrounding spaces and a
  /// written-out default port.
  @Test(arguments: [
    "WSS://Relay.Damus.io/", "  wss://relay.damus.io// ", "wss://RELAY.DAMUS.IO", "wss://relay.damus.io:443",
    "WSS://relay.damus.io:0443/",
  ])
  func aRelayListedAlreadyIsRefusedInAnotherCaseOrWithSlashes(_ entry: String) async throws {
    let model = try await model()
    model.newRelay = entry
    model.addRelay()
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays)
    #expect(model.relayRefusal?.contains("in the list already") == true)
  }

  @Test func anotherPortOfAListedHostIsAdded() async throws {
    let model = try await model()
    model.newRelay = "wss://relay.damus.io:8443"
    model.addRelay()
    #expect(model.relayRefusal == nil)
    #expect(model.draft.bootstrapRelays == SyncSettings().bootstrapRelays + ["wss://relay.damus.io:8443"])
  }

  @Test(arguments: ["WSS://Relay.Example.COM/", "wss://relay.example.com:443/", "wss://relay.example.com:00443"])
  func anAddedRelayIsStoredInTheFormTheSyncUses(_ entry: String) async throws {
    let model = try await model()
    model.newRelay = entry
    model.addRelay()
    #expect(model.relayRefusal == nil)
    #expect(model.draft.bootstrapRelays.last == "wss://relay.example.com")
  }

  @Test func theSameUnusableEntryIsRefusedAgainWhenTheListHoldsItAlready() async throws {
    backend.saved[FixtureData.account] = {
      var settings = SyncSettings()
      settings.bootstrapRelays.append(refused("localhost"))
      return settings
    }()
    let model = try await model()
    model.newRelay = refused("localhost")
    model.addRelay()
    #expect(model.draft.bootstrapRelays.count == 9)
    #expect(model.relayRefusal != nil)
  }

  @Test func aRelayPastTheLimitIsRefused() async throws {
    let model = try await model()
    model.draft.bootstrapRelays = (1...SyncSettings.maximumBootstrapRelays).map { "wss://relay.example.com/\($0)" }
    #expect(model.problems.isEmpty)
    model.newRelay = "wss://relay.example.com/17"
    model.addRelay()
    #expect(model.draft.bootstrapRelays.count == SyncSettings.maximumBootstrapRelays)
    #expect(model.relayRefusal?.contains("at most \(SyncSettings.maximumBootstrapRelays)") == true)
    model.removeRelay(at: 0)
    #expect(model.relayRefusal == nil)
    model.addRelay()
    #expect(model.draft.bootstrapRelays.last == "wss://relay.example.com/17")
  }

  /// A problem of the whole list does not refuse an entry: the list may be on its way to a usable one, and the
  /// problems say what is missing.
  @Test func aListProblemDoesNotRefuseTheEntryButBlocksSaving() async throws {
    let model = try await model()
    model.draft.bootstrapRelays = ["wss://relay.example.com"]
    model.removeRelay(at: 0)
    #expect(model.draft.bootstrapRelays == ["wss://relay.example.com"])
    model.draft.bootstrapRelays = ["wss://purplepag.es", "wss://relay.example.com"]
    model.removeRelay(at: 1)
    #expect(model.problems == [SyncSettings.Problem.onlyIndexRelays.message])
    #expect(!model.canSave)
    model.newRelay = "wss://yabu.me"
    model.addRelay()
    #expect(model.relayRefusal == nil)
    #expect(model.problems == [SyncSettings.Problem.noNonJapaneseRelay.message])
    model.newRelay = "wss://relay.example.com"
    model.addRelay()
    #expect(model.problems.isEmpty)
    #expect(model.canSave)
  }

  @Test func aLongRefusedEntryIsRepeatedCut() async throws {
    let model = try await model()
    let entry = "https://relay.example.com/" + String(repeating: "a", count: 4_000)
    model.newRelay = entry
    model.addRelay()
    let refusal = try #require(model.relayRefusal)
    let echoed = String(entry.prefix(SettingsModel.echoLimit - 1)) + "…"
    #expect(refusal.contains(echoed))
    #expect(!refusal.contains(String(entry.prefix(SettingsModel.echoLimit))))
    #expect(refusal.count < 300)
    #expect(announced.texts == [refusal])
    #expect(SettingsModel.echo("wss://relay.example.com") == "wss://relay.example.com")
    let exact = String(repeating: "b", count: SettingsModel.echoLimit)
    #expect(SettingsModel.echo(exact) == exact)
  }

  @Test func editingTheFieldClearsARefusal() async throws {
    let model = try await model()
    model.newRelay = "https://relay.example.com"
    model.addRelay()
    #expect(model.relayRefusal != nil)
    model.newRelay = "https://relay.example.com"
    #expect(model.relayRefusal != nil, "the same text is no edit")
    model.newRelay = "wss://relay.example.com"
    #expect(model.relayRefusal == nil)
  }

  @Test func theLastRelayCannotBeRemoved() async throws {
    let model = try await model()
    model.draft.bootstrapRelays = ["wss://relay.example.com", "wss://relay.example.net"]
    #expect(model.canRemoveRelays)
    model.removeRelay(at: 0)
    #expect(!model.canRemoveRelays)
    model.removeRelay(at: 0)
    #expect(model.draft.bootstrapRelays == ["wss://relay.example.net"])
    model.removeRelay(at: 5)
    #expect(model.draft.bootstrapRelays == ["wss://relay.example.net"])
  }

  @Test func theIndexRelaysAreMarkedInAnySpelling() {
    #expect(SettingsModel.isIndexRelay("wss://purplepag.es"))
    #expect(SettingsModel.isIndexRelay("wss://Directory.Yabu.me/"))
    #expect(!SettingsModel.isIndexRelay("wss://yabu.me"))
    #expect(!SettingsModel.isIndexRelay("not a relay"))
  }

  @Test func restoringTheDefaultsClearsARefusal() async throws {
    let model = try await model()
    model.newRelay = "https://relay.example.com"
    model.addRelay()
    #expect(model.relayRefusal != nil)
    model.restoreDefaultRelays()
    #expect(model.relayRefusal == nil)
  }

  @Test func savingAppliesTheDraftToTheSession() async throws {
    let model = try await model()
    model.draft.outboxBudget = 16
    await model.save()
    #expect(backend.saved[FixtureData.account]?.outboxBudget == 16)
    #expect(model.session.settings.outboxBudget == 16)
    #expect(!model.hasChanges)
    #expect(backend.syncs.count == 2)
  }

  /// The session's rule decides what a save restarts: a changed mobile data mode applies without a new sync.
  @Test func savingOnlyTheMobileDataModeKeepsTheSync() async throws {
    let model = try await model()
    model.draft.mobileDataMode = .on
    await model.save()
    #expect(backend.saved[FixtureData.account]?.mobileDataMode == .on)
    #expect(model.session.settings.mobileDataMode == .on)
    #expect(backend.syncs.count == 1)
    model.draft.bootstrapRelays.removeLast()
    await model.save()
    #expect(backend.syncs.count == 2)
  }

  @Test func aFailedSaveIsShownAndRevertDropsTheDraft() async throws {
    let model = try await model()
    backend.failSaving = true
    model.draft.outboxBudget = 10
    await model.save()
    #expect(model.saveError != nil)
    #expect(model.session.settings == SyncSettings())
    model.newRelay = "https://relay.example.com"
    model.addRelay()
    model.revert()
    #expect(model.draft == SyncSettings())
    #expect(model.saveError == nil)
    #expect(model.relayRefusal == nil)
    #expect(model.newRelay.isEmpty)
  }
}

/// What was typed into the field and not added.
extension SettingsModelTests {
  /// As on "Your relays": Save adds it, and the way to the page says that it is not saved.
  @Test func savingAddsTheTypedRelay() async throws {
    let model = try await model()
    model.newRelay = "wss://relay.example.com"
    #expect(model.canSave && model.readingNotice == "Not saved")
    await model.save()
    #expect(model.session.settings.bootstrapRelays.last == "wss://relay.example.com")
    #expect(model.newRelay.isEmpty && !model.hasChanges)
  }

  /// It leaves the field and is repeated nowhere.
  @Test func aPrivateKeyIsNoRelay() async throws {
    let model = try await model()
    model.newRelay = " \(FixtureData.writerNsec)"
    model.addRelay()
    #expect(model.newRelay.isEmpty && !model.hasChanges)
    #expect(announced.texts == ["Not added: this holds a private key."])
    #expect(model.relayRefusal == announced.texts.first)
  }
}

/// Relay names as the screen shows and speaks them.
extension SettingsModelTests {
  /// A refused entry with a bidi control is repeated in its display form: shown or spoken as typed, the control would
  /// reorder the rest of the refusal.
  @Test(arguments: ["wss://relay.example.com/\u{202E}moc.elpmaxe", "wss://relay.example.com/a\u{2067}b\u{2028}c"])
  func aRefusalRepeatsAnEntryWithABidiControlInItsDisplayForm(_ entry: String) async throws {
    let model = try await model()
    model.newRelay = entry
    model.addRelay()
    #expect(model.newRelay == entry)
    let refusal = try #require(model.relayRefusal)
    #expect(announced.texts == [refusal])
    #expect(refusal.contains(RelayURL.displayForm(of: entry)))
    #expect(refusal.contains("\u{FFFD}"))
    #expect(!refusal.unicodeScalars.contains { [0x202E, 0x2067, 0x2028].contains($0.value) })
  }

  /// A stored entry the rule refuses is listed among the problems in its display form.
  @Test func aStoredEntryWithABidiControlIsListedInItsDisplayForm() async throws {
    let entry = "wss://relay.example.com/\u{202E}"
    backend.saved[FixtureData.account] = {
      var settings = SyncSettings()
      settings.bootstrapRelays.append(entry)
      return settings
    }()
    let model = try await model()
    #expect(model.problems == ["Not a usable relay: wss://relay.example.com/\u{FFFD}"])
  }
}

extension SettingsModelTests {
  /// The relay for searches is entered on the search screen, while the settings are open behind another tab.
  @Test func savingKeepsTheRelayForSearches() async throws {
    let model = try await model()
    var settings = model.session.settings
    settings.searchRelay = "wss://search.example.com"
    try await model.session.apply(settings)
    #expect(!model.hasChanges)
    model.draft.mobileDataMode = .on
    await model.save()
    #expect(model.session.settings.searchRelay == "wss://search.example.com")
    #expect(model.session.settings.mobileDataMode == .on)
    #expect(backend.syncs.count == 1)
  }
  /// It has no Save, so nothing else that was changed is saved with it, and a later Save does not take it back.
  @Test func whatFoldsCountsAtOnce() async throws {
    let model = try await model()
    model.draft.mobileDataMode = .on
    await model.fold(.strong)
    #expect(backend.saved[FixtureData.account]?.spamFolding == .strong)
    #expect(backend.saved[FixtureData.account]?.mobileDataMode == .automatic)
    #expect(model.hasChanges)
    await model.save()
    #expect(model.session.settings.spamFolding == .strong && model.session.settings.mobileDataMode == .on)
    #expect(!model.hasChanges && backend.syncs.count == 1)
    backend.failSaving = true
    await model.fold(.off)
    #expect(model.foldingError != nil && model.session.settings.spamFolding == .strong)
  }

  /// On the row that leads to the page, and on the account's.
  @Test func whatIsNotSavedIsSaidOnTheWayThere() async throws {
    let model = try await model()
    #expect(model.notices.isEmpty)
    model.draft.outboxBudget = 16
    #expect(model.readingNotice == "Not saved" && model.notices == ["Not saved"])
    await model.save()
    #expect(model.readingNotice == nil && model.notices.isEmpty)
    model.pictureServer.address = "pictures.example.com"
    #expect(model.pictureServerNotice == "Not saved" && model.notices == ["Not saved"])
    model.pictureServer.revert()
    #expect(model.notices.isEmpty)
  }
}
