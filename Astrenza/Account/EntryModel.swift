import NostrKit
import Observation
import Sync
import SyncCore

/// The entry screen: one field for an npub or a NIP-05 address, a lookup that runs discovery for the account it names,
/// and the confirmation that starts the read-only account. Nothing here logs the entry or the address.
@MainActor @Observable
final class EntryModel {
  enum Stage: Equatable {
    case editing
    case resolving
    case discovering
    case failed(EntryProblem)
  }

  /// What the screen shows.
  enum Status: Equatable {
    case editing
    case resolving
    case discovering(DiscoveryMachine.Phase?)
    case found(AccountSummary)
    case failed(EntryProblem)
  }

  var text = "" {
    didSet {
      if text != oldValue { reset() }
    }
  }
  private(set) var stage = Stage.editing
  private(set) var session: AccountSession?
  /// Counts lookups and edits: a lookup that answers after a newer one began, or after the entry changed, is dropped.
  @ObservationIgnored private var lookups = 0
  /// Stops the dropped discoveries and then discards their stores; a new session waits for it.
  @ObservationIgnored private var discarding: Task<Void, Never>?
  @ObservationIgnored private let backend: any AccountBackend
  @ObservationIgnored private let confirmed: (AccountSession) async -> Void

  init(backend: any AccountBackend, confirmed: @escaping (AccountSession) async -> Void) {
    self.backend = backend
    self.confirmed = confirmed
  }

  var status: Status {
    switch stage {
    case .editing: return .editing
    case .resolving: return .resolving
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

  var canLookUp: Bool {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    switch stage {
    case .editing, .failed: return true
    case .resolving, .discovering: return false
    }
  }

  /// The paste button's strings: the first one replaces the field.
  func paste(_ strings: [String]) {
    guard let first = strings.first else { return }
    text = first.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Resolves the entry, then runs discovery for the account on its own store.
  func lookUp() async {
    guard canLookUp else { return }
    lookups += 1
    let lookup = lookups
    stage = .resolving
    let account: PublicKey
    do {
      account = try await backend.resolve(text)
    } catch {
      if lookup == lookups { stage = .failed(EntryProblem(error)) }
      return
    }
    guard lookup == lookups else { return }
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

  /// "Start read-only with this account": hands the discovered session over to the app.
  func confirm() async {
    guard case .found = status, let session else { return }
    self.session = nil
    stage = .editing
    await confirmed(session)
  }

  /// A changed entry drops the lookup and the discovery it started, and that account's store unless it was confirmed
  /// before.
  private func reset() {
    lookups += 1
    stage = .editing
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
    case .unrecognised: "Enter an npub, or a NIP-05 address such as name@example.com."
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
