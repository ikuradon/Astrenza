import ContentParser
import NostrCrypto
import NostrKit
import Observation
import Sync
import SyncCore

/// The entry screen: one field for an npub, a private key or a NIP-05 address, a lookup that runs discovery for the
/// account it names, and the confirmation that starts the account, which can write when a key was entered. The key is
/// taken out of the field as soon as it is whole, and saved only with the confirmation. An account of this device is not
/// looked up again, which would be a second sync on its store: the screen offers to open it. Nothing here logs the entry,
/// the key or the address.
@MainActor @Observable
final class EntryModel {
  enum Stage: Equatable {
    case editing
    case resolving
    case discovering
    case listed(AccountListEntry)
    /// Confirmed: the account opens once the one before it was left, which may take some seconds.
    case opening
    case failed(EntryProblem)
  }

  /// What the screen shows.
  enum Status: Equatable {
    case editing
    case resolving
    case discovering(DiscoveryMachine.Phase?)
    case found(AccountSummary)
    /// The account is on this device already.
    case listed(AccountListEntry)
    case opening
    case failed(EntryProblem)
  }

  var text = "" {
    didSet {
      guard text != oldValue else { return }
      reset()
      guard let entered = AccountEntry.privateKey(text) else { return }
      text = ""
      // After the field was emptied, which drops the key of the entry before.
      key = entered
      keysTaken += 1
    }
  }
  /// The private key entered, until the account is confirmed or the entry changes.
  private var key: SecretKey?
  /// Whole keys taken out of the field so far. Each one ends the field it was typed in: the same one shown again would
  /// still have the key in it.
  private(set) var keysTaken = 0
  /// The Keychain did not take the key: the account can still be opened read-only.
  private(set) var keyRefused = false
  private(set) var stage = Stage.editing
  private(set) var session: AccountSession?
  /// Counts lookups and edits: a lookup that answers after a newer one began, or after the entry changed, is dropped.
  @ObservationIgnored private var lookups = 0
  /// Stops the dropped discoveries and then discards their stores; a new session waits for it.
  @ObservationIgnored private var discarding: Task<Void, Never>?
  @ObservationIgnored private let backend: any AccountBackend
  @ObservationIgnored private let shownWriter: () -> AccountWriter?
  @ObservationIgnored private let openListed: (PublicKey) async -> Void
  @ObservationIgnored private let confirmed: (AccountSession) async -> Void

  /// `shownWriter`: the writer of the account shown behind this screen. `openListed`: opens an account of this device.
  init(
    backend: any AccountBackend, shownWriter: @escaping () -> AccountWriter? = { nil },
    openListed: @escaping (PublicKey) async -> Void = { _ in }, confirmed: @escaping (AccountSession) async -> Void
  ) {
    self.backend = backend
    self.shownWriter = shownWriter
    self.openListed = openListed
    self.confirmed = confirmed
  }

  var status: Status {
    switch stage {
    case .editing: return .editing
    case .resolving: return .resolving
    case .listed(let entry): return .listed(entry)
    case .opening: return .opening
    case .failed(let problem): return .failed(problem)
    case .discovering:
      guard let state = session?.state.discovery else { return .discovering(nil) }
      switch state.phase {
      case .finished: return state.account.map(Status.found) ?? .discovering(nil)
      case .running(let phase): return .discovering(phase)
      case .idle: return .discovering(nil)
      }
    }
  }

  /// The account the private key entered belongs to; the key itself is not for the screen.
  var keyAccount: PublicKey? { key?.publicKey }

  /// The field holds the start of a private key, a damaged one, or a whole one among other text: it is not shown.
  var hidesText: Bool { AccountEntry.beginsPrivateKey(text) || DraftTags.containsPrivateKey(text) }

  /// The account opened now can write: its key was entered, or is on the device from before.
  var opensWriting: Bool { key != nil || session?.writer.canWrite == true }

  var canLookUp: Bool {
    guard key != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    switch stage {
    case .editing, .failed: return true
    case .resolving, .discovering, .listed, .opening: return false
    }
  }

  /// Nothing can be entered or cancelled any more.
  var isOpening: Bool { stage == .opening }

  /// The paste button's strings: the first one replaces the field.
  func paste(_ strings: [String]) {
    guard let first = strings.first else { return }
    text = first.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Forgets the private key entered, and what was looked up for it.
  func clearKey() { reset() }

  /// Forgets everything entered and looked up: the screen closes.
  func clear() {
    text = ""
    reset()
  }

  /// Resolves the entry, then runs discovery for the account on its own store, unless it is on this device already.
  func lookUp() async {
    guard canLookUp else { return }
    lookups += 1
    let lookup = lookups
    guard !hidesText else {
      stage = .failed(.damagedKey)
      return
    }
    stage = .resolving
    let account: PublicKey
    do {
      account = if let key { key.publicKey } else { try await backend.resolve(text) }
    } catch {
      if lookup == lookups { stage = .failed(EntryProblem(error)) }
      return
    }
    guard lookup == lookups else { return }
    if backend.accounts.contains(account) {
      let entry = await backend.entry(for: account)
      if lookup == lookups { stage = .listed(entry) }
    } else {
      await discover(account, for: lookup)
    }
  }

  private func discover(_ account: PublicKey, for lookup: Int) async {
    if let discarding {
      await discarding.value
      guard lookup == lookups else { return }
    }
    let session: AccountSession
    do {
      session = try AccountSession(account: account, backend: backend)
    } catch {
      backend.discardUnconfirmed(account)
      stage = .failed(.storeUnavailable)
      return
    }
    self.session = session
    stage = .discovering
    await session.start()
  }

  /// Hands the discovered session over to the app, or has the account of this device opened, after its key was saved. When
  /// the Keychain refuses the key, the account stays here, to try again or to open it `readOnly`: without this key.
  func confirm(readOnly: Bool = false) async {
    if case .listed(let entry) = stage { return await open(entry, with: readOnly ? nil : key) }
    guard case .found = status, let session else { return }
    let key = readOnly ? nil : key
    // Handed over before the first wait: a second tap finds nothing to confirm.
    (self.session, self.key, stage) = (nil, nil, .opening)
    if let key {
      do {
        try await session.writer.addKey(key)
      } catch {
        (self.session, self.key, stage, keyRefused) = (session, key, .discovering, true)
        return
      }
    }
    keyRefused = false
    await confirmed(session)
    if isOpening { stage = .editing }
  }

  private func open(_ entry: AccountListEntry, with key: SecretKey?) async {
    guard backend.accounts.contains(entry.account) else {
      // It was removed meanwhile: a key saved now would stay without an account that shows or removes it.
      stage = .editing
      return await lookUp()
    }
    (self.key, stage) = (nil, .opening)
    if let key {
      do {
        // Through the writer of the account shown, whose running session can write at once.
        if let writer = shownWriter(), writer.account == entry.account {
          try await writer.addKey(key)
        } else {
          try backend.keys.save(key, for: entry.account)
        }
      } catch {
        (self.key, stage, keyRefused) = (key, .listed(entry), true)
        return
      }
    }
    keyRefused = false
    await openListed(entry.account)
    if isOpening { stage = .editing }
  }

  /// A changed entry drops the private key, the lookup and the discovery it started, and that account's store unless it
  /// was confirmed before.
  private func reset() {
    lookups += 1
    stage = .editing
    key = nil
    keyRefused = false
    if let session {
      self.session = nil
      let earlier = discarding
      discarding = Task { [backend] in
        await earlier?.value
        await session.stop()
        backend.discardUnconfirmed(session.account)
      }
    }
  }
}

/// Why a lookup failed, worded without the entry or the address (they are never echoed or logged).
enum EntryProblem: Hashable, Sendable {
  case unrecognised
  /// An entry that begins as a private key does and is no valid one.
  case damagedKey
  case lookup(NIP05LookupError)
  case storeUnavailable

  init(_ failure: AccountEntry.Failure) {
    switch failure {
    case .unrecognised: self = .unrecognised
    case .lookup(let error): self = .lookup(error)
    }
  }

  var message: String {
    switch self {
    case .unrecognised: "Enter an npub, an nsec, or a NIP-05 address such as name@example.com."
    case .damagedKey:
      "This private key is not complete, has a mistake in it or has other text around it. Copy only the key."
    case .lookup(let error): Self.message(error)
    case .storeUnavailable: "The account's storage on this device could not be opened."
    }
  }

  private static func message(_ error: NIP05LookupError) -> String {
    switch error {
    case .notAPublicHost: "This NIP-05 address does not name a public server."
    case .redirectRefused: "The NIP-05 server answered with a redirect, which is not followed."
    case .notHTTPS: "The NIP-05 server must answer over HTTPS."
    case .network: "The NIP-05 server could not be reached. Check the connection and try again."
    case .timedOut: "The NIP-05 server did not answer in time. Try again later."
    case .status(let code): "The NIP-05 server answered with HTTP status \(code)."
    case .tooLarge: "The NIP-05 server sent a document that is too large."
    case .invalidDocument: "The NIP-05 server sent a document that could not be read."
    case .nameNotFound: "The NIP-05 server does not know this name."
    case .otherKey: "The NIP-05 server names a different key for this address."
    }
  }
}
