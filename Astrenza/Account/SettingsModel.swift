import Accessibility
import ContentParser
import Foundation
import Observation
import RelayCore
import Sync
import SyncCore

/// The settings of the account shown: a draft of how it syncs, its problems as the user edits it, and saving it.
@MainActor @Observable
final class SettingsModel {
  var draft: SyncSettings
  /// The relay being typed into the bootstrap list. Editing it clears a refusal, which spoke of the entry before.
  var newRelay = "" {
    didSet { if newRelay != oldValue { relayRefusal = nil } }
  }
  /// Why the relay last typed was not added, as the settings word it; cleared once the list or the field changes.
  private(set) var relayRefusal: String?
  private(set) var saveError: String?
  private(set) var foldingError: String?
  /// The relays to read from of the account's newest relay list; nil when this device holds no list.
  private var listedReadRelays: [RelayURL]?
  private var hasLookedForList = false
  @ObservationIgnored let session: AccountSession
  /// The relays being edited on "Your relays": here, so that a tap on the tab, which leaves that screen, loses nothing.
  @ObservationIgnored let ownRelays: OwnRelaysModel
  @ObservationIgnored let messageRelays: OwnRelaysModel
  @ObservationIgnored let pictureServer: PictureServerModel
  let privateKey: PrivateKeyModel
  /// Speaks a refusal to VoiceOver: the reason appears above the field, behind the reader's place in the form.
  @ObservationIgnored private let announce: @MainActor (String) -> Void

  init(
    session: AccountSession,
    announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) {
    self.session = session
    self.announce = announce
    ownRelays = OwnRelaysModel(writer: session.writer, announce: announce)
    messageRelays = OwnRelaysModel(writer: session.writer, list: .messages, announce: announce)
    pictureServer = PictureServerModel(writer: session.writer)
    privateKey = PrivateKeyModel(writer: session.writer)
    draft = session.settings
  }

  /// The defaults the screen shows beside the budgets (S1, R7).
  static let defaults = SyncSettings()

  /// What keeps the draft from being saved, as the settings word it.
  var problems: [String] { draft.problems.map(\.message) }
  var hasChanges: Bool { edited != session.settings || hasTypedRelay }
  /// An address that was typed and not added counts: Save adds it.
  private var hasTypedRelay: Bool { !newRelay.allSatisfy(\.isWhitespace) }
  /// The draft with what counts at once elsewhere as it is now: the relay for searches, entered on the search screen, and
  /// what folds.
  private var edited: SyncSettings {
    var edited = draft
    edited.searchRelay = session.settings.searchRelay
    edited.spamFolding = session.settings.spamFolding
    return edited
  }
  var canSave: Bool { hasTypedRelay || hasChanges && isSavable }
  private var isSavable: Bool { draft.problems.isEmpty && !(turnsOwnRelaysOn && !hasOwnRelays) }
  /// Why Save is off although the draft changed, for VoiceOver at the Save button (the problems are listed at the end
  /// of the form).
  var saveHint: String? {
    guard hasChanges, !canSave, !problems.isEmpty else { return nil }
    return Sentences.joined([String(localized: "Cannot save yet.")] + problems)
  }
  private var turnsOwnRelaysOn: Bool { draft.mode == .ownRelays && session.settings.mode != .ownRelays }
  /// There is a relay that "My relays only" could read.
  private var hasOwnRelays: Bool {
    !(listedReadRelays ?? session.state.discovery.account?.ownReadRelays ?? []).isEmpty
  }
  /// The account could post and be reached if it had a relay list. One that only reads can make none.
  var hasNoRelayList: Bool {
    session.writer.canWrite && hasLookedForList && listedReadRelays == nil && !hasOwnRelays
      && session.state.discovery.phase == .finished
  }
  /// "My relays only" can be left without a relay list, not turned on.
  var canChooseMode: Bool { hasOwnRelays || draft.mode == .ownRelays }
  /// Why "My relays only" cannot be turned on, or reads nothing.
  var modeProblem: String? {
    if hasOwnRelays { return nil }
    if session.settings.mode == .ownRelays {
      return String(localized: "Your relay list names no relay to read from now, so nothing new is read.")
    }
    if session.state.discovery.phase != .finished {
      return String(localized: "\"My relays only\" can be turned on once your relay list was found.")
    }
    return session.writer.canWrite
      ? String(
        localized: """
          "My relays only" needs a relay list that says where you read, and you have none. You can make one under \
          "Your relays", on the account's page.
          """)
      : String(
        localized: """
          "My relays only" cannot be turned on: this account has no relay list that says where it reads.
          """)
  }
  /// How many of the follows "My relays only" leaves out; nil until that is known.
  var missingPeople: String? {
    guard let missing = session.unseen.people?.count, let account = session.state.discovery.account else {
      return session.unseen.isAsking ? String(localized: "Looking for who is missing.") : nil
    }
    if missing == 0 {
      return String(localized: "Something was found there from everybody you follow in the last 30 days.")
    }
    return String(
      localized: """
        Nothing was found there from \(missing) of the \(account.followCount) people you follow in the last 30 days. \
        Relay diagnostics, under Advanced, lists them.
        """)
  }
  /// The relay budget the stepper offers: from the mobile data budget up to the socket cap, which the screen does not
  /// edit. The save's rule stays the authority; the bounds only keep the stepper from offering a value it refuses.
  var outboxBudgetRange: ClosedRange<Int> {
    let upper = max(1, draft.socketCap)
    return min(max(1, draft.mobileDataBudget), upper)...upper
  }
  /// The mobile data budget the stepper offers: up to the relay budget (and the socket cap).
  var mobileDataBudgetRange: ClosedRange<Int> { 1...max(1, min(draft.outboxBudget, draft.socketCap)) }
  /// At least one bootstrap relay stays: the last one cannot be removed.
  var canRemoveRelays: Bool { draft.bootstrapRelays.count > 1 }

  /// Adds the typed relay when the save's own rule takes it. A relay the rule refuses (not a usable relay, listed
  /// already, or one past the limit) is not added and stays in the field, with the reason. A problem of the whole list
  /// (only index relays, none outside Japan) does not refuse an entry: the list may still be on its way there, and the
  /// problems below the list say it.
  func addRelay() {
    let relay = newRelay.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !relay.isEmpty else { return }
    guard !DraftTags.containsPrivateKeyPiece(inAddress: relay) else {
      newRelay = ""
      return refuse(String(localized: "Not added: this holds a private key."))
    }
    var candidate = draft
    candidate.bootstrapRelays.append(relay)
    // Counted, not compared as a set: the same unusable entry typed twice is a second problem.
    var before = draft.problems
    let introduced = candidate.problems.filter { problem in
      guard let index = before.firstIndex(of: problem) else { return true }
      before.remove(at: index)
      return false
    }
    if let refusal = introduced.lazy.compactMap(Self.refusal).first { return refuse(refusal) }
    // The form the sync uses, so the list shows what is read (an entry taken is a usable relay).
    candidate.bootstrapRelays[candidate.bootstrapRelays.count - 1] = RouteDiscovery.usableRelay(relay)?.string ?? relay
    draft = candidate
    newRelay = ""
    relayRefusal = nil
  }

  private func refuse(_ reason: String) {
    relayRefusal = reason
    announce(reason)
  }

  func removeRelay(at index: Int) {
    guard canRemoveRelays, draft.bootstrapRelays.indices.contains(index) else { return }
    draft.bootstrapRelays.remove(at: index)
    relayRefusal = nil
  }

  func restoreDefaultRelays() {
    draft.bootstrapRelays = Self.defaults.bootstrapRelays
    relayRefusal = nil
  }

  /// An index relay answers lookups only and is never read from (R10).
  static func isIndexRelay(_ text: String) -> Bool {
    RouteDiscovery.usableRelay(text).map(BootstrapRelays.isIndex) ?? false
  }

  /// The list as this device holds it: one made a moment ago under "Your relays" counts.
  func findOwnRelays() async {
    let list = await session.writer.stored(.relays)
    listedReadRelays = list.map { ReadRule.readRelays(of: session.account, lists: [$0]) }
    hasLookedForList = true
  }

  func revert() {
    draft = session.settings
    newRelay = ""
    relayRefusal = nil
    saveError = nil
  }

  func save() async {
    guard canSave else { return }
    if hasTypedRelay {
      addRelay()
      guard relayRefusal == nil else { return }
    }
    // The list may still be one that cannot be saved: the screen says why.
    guard hasChanges, isSavable else { return }
    do {
      try await session.apply(edited)
      saveError = nil
    } catch {
      saveError = String(localized: "The settings could not be saved.")
    }
  }

  /// How strongly what looks like spam folds. Nothing restarts for it, so it counts at once, and nothing else that was
  /// changed is saved with it.
  func fold(_ folding: SyncSettings.SpamFolding) async {
    var new = session.settings
    new.spamFolding = folding
    do {
      try await session.apply(new)
      foldingError = nil
    } catch {
      foldingError = String(localized: "The settings could not be saved.")
    }
  }

  /// The longest entry a refusal repeats whole: a pasted page would make a tall row and a long announcement.
  static let echoLimit = 80

  /// The entry as a refusal repeats it: in its display form (`RelayURL.displayForm(of:)`), cut to `echoLimit`
  /// characters, the cut marked with an ellipsis.
  static func echo(_ text: String) -> String {
    let shown = RelayURL.displayForm(of: text)
    return shown.count > echoLimit ? String(shown.prefix(echoLimit - 1)) + "…" : shown
  }

  /// Why an entry is refused, for the problems that refuse one.
  private static func refusal(_ problem: SyncSettings.Problem) -> String? {
    switch problem {
    case .unusableRelay(let text):
      String(
        localized: """
          Not added: \(echo(text)) is not a usable relay. A relay address starts with wss:// and names a public host; \
          IP addresses and local names are refused.
          """)
    case .duplicateRelay(let text): String(localized: "Not added: \(echo(text)) is in the list already.")
    case .tooManyBootstrapRelays:
      String(localized: "Not added: the list holds at most \(SyncSettings.maximumBootstrapRelays) relays.")
    default: nil
    }
  }
}
