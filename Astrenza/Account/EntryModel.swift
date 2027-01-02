import ContentParser
import NostrCrypto
import NostrKit
import Observation
import RemoteSigner
import SignerCore
import Sync
import SyncCore

/// The entry screen: one field for an npub, a private key, a NIP-05 address or a remote signer's, a lookup that runs
/// discovery for the account it names, and the confirmation that starts the account, which can write when a key was
/// entered or a signer connected. The key is taken out of the field as soon as it is whole, and saved only with the
/// confirmation, as a signer's connection is. An account of this device is not looked up again, which would be a second
/// sync on its store: the screen offers to open it. Nothing here logs the entry, the key or the address.
@MainActor @Observable
final class EntryModel {
  enum Stage: Equatable {
    case editing
    case resolving
    /// The remote signer whose address was entered is asked which account it signs for.
    case connecting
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
    case connecting
    case discovering(DiscoveryMachine.Phase?)
    /// Nobody can be asked without a network. It goes on by itself once there is one.
    case offline
    /// No relay answered: this says nothing of the account.
    case unanswered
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
      credential = .key(entered)
      keysTaken += 1
    }
  }
  /// The private key entered or the signer connected, until the account is confirmed or the entry changes.
  private(set) var credential: SigningCredential?
  /// The screen that shows a signer the code to scan.
  var connecting: SignerPairingModel? {
    didSet { if connecting !== oldValue { oldValue?.stop() } }
  }
  /// Asks the signer whose address was entered.
  private(set) var asking: SignerPairingModel?
  /// Whole keys taken out of the field so far. Each one ends the field it was typed in: the same one shown again would
  /// still have the key in it.
  private(set) var keysTaken = 0
  /// The Keychain did not take the key or the connection: the account can still be opened read-only.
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
    case .connecting: return .connecting
    case .listed(let entry): return .listed(entry)
    case .opening: return .opening
    case .failed(let problem): return .failed(problem)
    case .discovering:
      guard let session else { return .discovering(nil) }
      let state = session.state.discovery
      switch state.phase {
      case .finished where state.isUnanswered: return .unanswered
      case .finished: return state.account.map(Status.found) ?? .discovering(nil)
      case .running where session.state.paused == .networkPathDown: return .offline
      case .running(let phase): return .discovering(phase)
      case .idle: return .discovering(nil)
      }
    }
  }

  /// The field holds the start of a private key, a damaged one, or a whole one among other text.
  var holdsKey: Bool { AccountEntry.beginsPrivateKey(text) || DraftTags.containsPrivateKey(text) }

  /// What the field holds is not shown: a private key, or an address with a secret, which stays there while its signer is
  /// asked and when that came to nothing.
  var hidesText: Bool { holdsKey || BunkerAddress.holdsSecret(text) }

  /// The account opened now can write: its key was entered or its signer connected, or it could before.
  var opensWriting: Bool { credential != nil || session?.writer.canWrite == true }

  var canLookUp: Bool {
    guard credential != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    switch stage {
    case .editing, .failed: return true
    case .discovering: return status == .unanswered
    case .resolving, .connecting, .listed, .opening: return false
    }
  }

  /// Nothing can be entered or cancelled any more.
  var isOpening: Bool { stage == .opening }

  /// The paste button's strings: the first one replaces the field.
  func paste(_ strings: [String]) {
    guard let first = strings.first else { return }
    text = first.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Forgets the private key entered or the signer connected, and what was looked up for it.
  func clearCredential() { reset() }

  /// Opens the screen with the code for a signer.
  func connectSigner() {
    connecting = SignerPairingModel(backend: backend) { [weak self] paired in
      self?.use(paired)
      // On its own: what waited for the signer ends with the screen that `use` closes.
      Task { await self?.lookUp() }
      return nil
    }
  }

  /// A signer answered: its account takes the place of what was entered.
  private func use(_ paired: PairedSigner) {
    text = ""
    reset()
    credential = .signer(paired)
    keysTaken += 1
    connecting = nil
  }

  /// Asks the signer whose address was entered.
  private func ask(_ address: String, for lookup: Int) async {
    let signer = SignerPairingModel(backend: backend)
    do throws(SignerFailure) {
      let bunker: BunkerAddress
      do { bunker = try BunkerAddress(address) } catch {
        stage = .failed(.bunker(error))
        return
      }
      (asking, stage) = (signer, .connecting)
      let paired = try await signer.pair(bunker)
      guard lookup == lookups else { return }
      use(paired)
    } catch {
      if lookup == lookups { (asking, stage) = (nil, .failed(.signer(error))) }
      return
    }
    await lookUp()
  }

  /// Forgets everything entered and looked up: the screen closes.
  func clear() {
    text = ""
    connecting = nil
    reset()
  }

  /// Resolves the entry, then runs discovery for the account on its own store, unless it is on this device already.
  /// Asks again when no relay answered.
  func lookUp() async {
    guard canLookUp else { return }
    if status == .unanswered, let session { return await session.discoverAgain() }
    lookups += 1
    let lookup = lookups
    guard !holdsKey else {
      stage = .failed(.damagedKey)
      return
    }
    if credential == nil, BunkerAddress.isMeant(by: text) { return await ask(text, for: lookup) }
    stage = .resolving
    let account: PublicKey
    do {
      account = if let credential { credential.account } else { try await backend.resolve(text) }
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

  /// Hands the discovered session over to the app, or has the account of this device opened, after its key or its signer
  /// was saved. When the Keychain refuses, the account stays here, to try again or to open it `readOnly`: without them.
  func confirm(readOnly: Bool = false) async {
    if case .listed(let entry) = stage { return await open(entry, with: readOnly ? nil : credential) }
    guard case .found = status, let session else { return }
    let credential = readOnly ? nil : credential
    // Handed over before the first wait: a second tap finds nothing to confirm.
    (self.session, self.credential, stage) = (nil, nil, .opening)
    if let credential {
      do {
        try await session.writer.keep(credential)
      } catch {
        (self.session, self.credential, stage, keyRefused) = (session, credential, .discovering, true)
        return
      }
    }
    keyRefused = false
    await confirmed(session)
    if isOpening { stage = .editing }
  }

  private func open(_ entry: AccountListEntry, with credential: SigningCredential?) async {
    guard backend.accounts.contains(entry.account) else {
      // It was removed meanwhile: a key saved now would stay without an account that shows or removes it.
      stage = .editing
      return await lookUp()
    }
    (self.credential, stage) = (nil, .opening)
    if let credential {
      do {
        // Through the writer of the account shown, whose running session can write at once.
        if let writer = shownWriter(), writer.account == entry.account {
          try await writer.keep(credential)
        } else {
          try backend.keep(credential, for: entry.account)
        }
      } catch {
        (self.credential, stage, keyRefused) = (credential, .listed(entry), true)
        return
      }
    }
    keyRefused = false
    await openListed(entry.account)
    if isOpening { stage = .editing }
  }

  /// A changed entry drops the private key or the signer, the lookup and the discovery it started, and that account's
  /// store unless it was confirmed before.
  private func reset() {
    lookups += 1
    stage = .editing
    credential = nil
    asking?.stop()
    asking = nil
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
