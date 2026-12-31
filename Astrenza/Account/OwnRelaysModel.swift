import Accessibility
import Compose
import Foundation
import NostrKit
import Observation

/// The account's own relays as the user edits them (docs/spec.md, "Profile and relays"), saved as one change; or those
/// it takes direct messages on, a list of its own whose relays all have one use.
@MainActor @Observable
final class OwnRelaysModel {
  enum List {
    case posts
    case messages
  }

  let list: List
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
  /// The stored list the user began with.
  private(set) var shown: [RelayListEntry] = []
  /// What the screen began with: the stored list, or without one the relays offered for a first one.
  private var start: [RelayListEntry] = []
  /// The stored list was read.
  private(set) var isOpen = false
  @ObservationIgnored let writer: AccountWriter
  /// What is suggested for the list; nil for the one of messages.
  @ObservationIgnored let suggestions: RelayAdviceModel?
  /// Speaks a refusal to VoiceOver: the reason appears above the field, behind the reader's place in the form.
  @ObservationIgnored private let announce: @MainActor (String) -> Void

  init(
    writer: AccountWriter, list: List = .posts,
    announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) {
    self.writer = writer
    self.list = list
    self.announce = announce
    suggestions = list == .posts ? RelayAdviceModel(writer: writer) : nil
  }

  var hasChanges: Bool { relays != shown }
  /// Something is lost by leaving, an address that was typed and not added too.
  var isEdited: Bool { relays != start || hasTypedRelay }
  /// An address that was typed and not added counts: Save adds it.
  var canSave: Bool { !isSaving && (hasTypedRelay || hasChanges && listProblem == nil) }
  var hasTypedRelay: Bool { !newRelay.allSatisfy(\.isWhitespace) }
  /// What keeps the edited list from being saved.
  var listProblem: String? {
    guard hasChanges else { return nil }
    if list == .messages {
      return MessageRelays.problem(with: relays) == nil
        ? nil : String(localized: "Add a relay: without one nobody could send you messages.")
    }
    guard let problem = OwnRelays.problem(with: relays) else { return nil }
    return problem == .noReadRelay
      ? String(localized: "Add a relay for reading: without one nobody could reach you.")
      : String(localized: "Add a relay for writing: without one you could not post.")
  }

  /// The most relays the list may have when one is added.
  var limit: Int { list == .messages ? MessageRelays.limit : OwnRelays.limit }

  /// Suggestions for the list as it is now, for whoever can change it.
  var advice: [RelayAdvice] {
    guard isOpen, writer.canWrite else { return [] }
    return suggestions?.lines(for: relays) ?? []
  }

  private func stored() async -> [RelayListEntry] {
    switch list {
    case .posts: OwnRelays.relays(in: await writer.stored(.relays))
    case .messages: MessageRelays.relays(in: await writer.stored(.messageRelays))
    }
  }

  /// Reads the stored list, also once more when the screen comes back, unless something was changed on it.
  func open() async {
    await openList()
    await suggestions?.open()
  }

  private func openList() async {
    guard relays == start, !isSaving else { return }
    let stored = await stored()
    let offers = list == .messages && stored.isEmpty && writer.canWrite
    let offered = offers ? MessageRelays.suggested(from: await writer.stored(.relays)) : stored
    guard relays == start else { return }
    (shown, start, relays, isOpen) = (stored, offered, offered, true)
  }

  func add() {
    let address = newRelay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard hasTypedRelay else { return }
    do {
      relays.append(try OwnRelays.entry(address, addedTo: relays, limit: limit))
      newRelay = ""
    } catch {
      let message = Self.message(error, address, limit: limit)
      refusal = message
      announce(message)
    }
  }

  func remove(_ relay: RelayListEntry) { relays.removeAll { $0 == relay } }

  func take(_ advice: RelayAdvice) { relays = advice.changed }

  func use(_ relay: RelayListEntry, for use: RelayUse) {
    guard let index = relays.firstIndex(of: relay) else { return }
    relays[index] = RelayListEntry(url: relay.url, read: use != .write, write: use != .read)
  }

  func revert() {
    relays = start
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
      switch list {
      case .posts: try await writer.saveRelays(relays, from: shown)
      case .messages: try await writer.saveMessageRelays(relays, from: shown)
      }
      // What was saved, with what another app had changed.
      let stored = await stored()
      (shown, start, relays) = (stored, stored, stored)
    } catch {
      problem = error
      announce(error.message)
    }
    isSaving = false
  }

  /// An address that holds a private key is never repeated.
  static func message(_ refusal: OwnRelays.Refusal, _ address: String, limit: Int) -> String {
    let shown = refusal == .containsPrivateKey ? "" : SettingsModel.echo(address)
    return switch refusal {
    case .containsPrivateKey: String(localized: "Not added: this holds a private key.")
    case .unusable:
      String(
        localized: """
          Not added: \(shown) is not a usable relay. A relay address starts with wss:// and names a public host; IP \
          addresses and local names are refused.
          """)
    case .index: String(localized: "Not added: \(shown) only holds profiles and lists. No post can be sent there.")
    case .listed: String(localized: "Not added: \(shown) is in the list already.")
    case .tooMany: String(localized: "Not added: the list holds at most \(limit) relays.")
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
