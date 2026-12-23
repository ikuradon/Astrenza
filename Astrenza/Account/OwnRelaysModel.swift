import Accessibility
import Compose
import Foundation
import NostrKit
import Observation

/// The account's own relays as the user edits them (docs/spec.md, "Profile and relays"), saved as one change.
@MainActor @Observable
final class OwnRelaysModel {
  private(set) var relays: [RelayListEntry] = [] {
    didSet { problem = nil }
  }
  /// The address being typed. Editing it clears a refusal, which spoke of the one before.
  var newRelay = "" {
    didSet { if newRelay != oldValue { refusal = nil } }
  }
  /// Why the address last typed was not added.
  private(set) var refusal: String?
  /// Why the last save changed nothing. The relays stay as they were edited.
  private(set) var problem: WriteProblem?
  private(set) var isSaving = false
  /// The list the user began with.
  private(set) var shown: [RelayListEntry] = []
  /// The stored list was read.
  private(set) var isOpen = false
  @ObservationIgnored let writer: AccountWriter
  /// Speaks a refusal to VoiceOver: the reason appears above the field, behind the reader's place in the form.
  @ObservationIgnored private let announce: @MainActor (String) -> Void

  init(
    writer: AccountWriter,
    announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) {
    self.writer = writer
    self.announce = announce
  }

  var hasChanges: Bool { relays != shown }
  /// Something is lost by leaving, an address that was typed and not added too.
  var isEdited: Bool { hasChanges || hasTypedRelay }
  /// An address that was typed and not added counts: Save adds it.
  var canSave: Bool { !isSaving && (hasTypedRelay || hasChanges && listProblem == nil) }
  var hasTypedRelay: Bool { !newRelay.allSatisfy(\.isWhitespace) }
  /// What keeps the edited list from being saved.
  var listProblem: String? {
    guard hasChanges, let problem = OwnRelays.problem(with: relays) else { return nil }
    return problem == .noReadRelay
      ? "Add a relay for reading: without one nobody could reach you."
      : "Add a relay for writing: without one you could not post."
  }

  /// Reads the stored list, also once more when the screen comes back, unless something was changed on it.
  func open() async {
    guard !hasChanges, !isSaving else { return }
    let stored = OwnRelays.relays(in: await writer.stored(.relays))
    guard !hasChanges else { return }
    (shown, relays, isOpen) = (stored, stored, true)
  }

  func add() {
    let address = newRelay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard hasTypedRelay else { return }
    do {
      relays.append(try OwnRelays.entry(address, addedTo: relays))
      newRelay = ""
    } catch {
      let message = Self.message(error, address)
      refusal = message
      announce(message)
    }
  }

  func remove(_ relay: RelayListEntry) { relays.removeAll { $0 == relay } }

  func use(_ relay: RelayListEntry, for use: RelayUse) {
    guard let index = relays.firstIndex(of: relay) else { return }
    relays[index] = RelayListEntry(url: relay.url, read: use != .write, write: use != .read)
  }

  func revert() {
    relays = shown
    newRelay = ""
    problem = nil
  }

  func save() async {
    guard canSave else { return }
    add()
    // The address was refused, or the list is not one to save yet: the screen says why.
    guard !hasTypedRelay, hasChanges, listProblem == nil else { return }
    isSaving = true
    do {
      try await writer.saveRelays(relays, from: shown)
      // What was saved, with what another app had changed.
      let stored = OwnRelays.relays(in: await writer.stored(.relays))
      (shown, relays) = (stored, stored)
    } catch {
      problem = error
      announce(error.message)
    }
    isSaving = false
  }

  /// An address that holds a private key is never repeated.
  private static func message(_ refusal: OwnRelays.Refusal, _ address: String) -> String {
    let shown = refusal == .containsPrivateKey ? "" : SettingsModel.echo(address)
    return switch refusal {
    case .containsPrivateKey: "Not added: this holds a private key."
    case .unusable:
      "Not added: \(shown) is not a usable relay. A relay address starts with wss:// and names a public host; IP "
        + "addresses and local names are refused."
    case .index: "Not added: \(shown) only holds profiles and lists. No post can be sent there."
    case .listed: "Not added: \(shown) is in the list already."
    case .tooMany: "Not added: the list holds at most \(OwnRelays.limit) relays."
    }
  }
}

/// What the account uses one of its relays for.
enum RelayUse: CaseIterable {
  case both
  case read
  case write

  init(_ relay: RelayListEntry) { self = relay.read ? (relay.write ? .both : .read) : .write }
}
