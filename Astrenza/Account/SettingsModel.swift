import Foundation
import Observation
import Sync

/// The settings screen: a draft of the account's sync settings, its problems as the user edits it, and saving it.
@MainActor @Observable
final class SettingsModel {
  var draft: SyncSettings
  /// The relay being typed into the bootstrap list.
  var newRelay = ""
  private(set) var saveError: String?
  @ObservationIgnored let session: AccountSession

  init(session: AccountSession) {
    self.session = session
    draft = session.settings
  }

  /// What keeps the draft from being saved, as the settings word it.
  var problems: [String] { draft.problems.map(\.description) }
  var hasChanges: Bool { draft != session.settings }
  var canSave: Bool { hasChanges && draft.problems.isEmpty }

  func addRelay() {
    let relay = newRelay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !relay.isEmpty else { return }
    draft.bootstrapRelays.append(relay)
    newRelay = ""
  }

  func removeRelays(at offsets: IndexSet) {
    draft.bootstrapRelays.remove(atOffsets: offsets)
  }

  func restoreDefaultRelays() {
    draft.bootstrapRelays = SyncSettings().bootstrapRelays
  }

  func revert() {
    draft = session.settings
    saveError = nil
  }

  func save() async {
    guard canSave else { return }
    do {
      try await session.apply(draft)
      saveError = nil
    } catch {
      saveError = "The settings could not be saved."
    }
  }
}
