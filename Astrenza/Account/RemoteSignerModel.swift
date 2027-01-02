import AccountKeys
import NostrKit
import Observation
import RelayCore
import RemoteSigner
import SignerCore

/// The account's remote signer (docs/spec.md, "Signing in"): the connection kept for it, whether it answers, the page it
/// wants opened, and whether the user waits for it. One per `AccountWriter`, which hands `signer` to whatever writes: what
/// writes learns nothing of a signer but that it may take long.
@MainActor @Observable
final class RemoteSignerModel {
  let account: PublicKey
  /// The relays the signer is asked on; nil while the account has none.
  private(set) var relays: [RelayURL]?
  private(set) var condition = SignerCondition.asking
  private(set) var isChecking = false
  /// The page the signer wants opened, to ask the user about.
  private(set) var page: SignerPage?
  /// Who waits for the signer.
  enum Waiter {
    /// Something the user did.
    case user
    /// A relay that wants to know who reads or writes there (AUTH): nothing goes on there before.
    case relay
  }

  /// Those who wait for longer than a signer that signs by itself takes.
  private var late: Set<Waiter> = []
  /// Something the user did waits for the signer.
  var isWaiting: Bool { late.contains(.user) }
  var relayWaits: Bool { late.contains(.relay) }
  /// What signs, and reads the account's private lists. It stays the same until the connection changes, also once it was
  /// closed: it then says so to whoever asks.
  @ObservationIgnored private(set) var signer: RemoteSigner?
  @ObservationIgnored private var connection: SignerConnection?
  @ObservationIgnored private let backend: any AccountBackend
  /// Counts the connections, so that nothing a closed one still says is taken for the next one's.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var isOpened = false
  @ObservationIgnored private var isClosed = false
  @ObservationIgnored private var waits: [Waiter: Int] = [:]
  @ObservationIgnored private var notices: [Waiter: Task<Void, Never>] = [:]
  /// How long an answer takes that nobody has to be told about.
  @ObservationIgnored private let patience: Duration
  /// The same for a relay. Nobody did anything for that, and at a launch the signer itself is only being connected to.
  private static let relayPatience = Duration.seconds(5)

  init(account: PublicKey, backend: any AccountBackend, patience: Duration = .seconds(1)) {
    self.account = account
    self.backend = backend
    self.patience = patience
  }

  var isConnected: Bool { relays != nil }

  /// Reads the kept connection again. `isWanted`: false for an account whose own key is here.
  func refresh(isWanted: Bool) throws(AccountKeyError) {
    let kept = isWanted ? try backend.connections.connection(for: account) : nil
    guard kept?.clientKey.publicKey != connection?.clientKey.publicKey else { return }
    if let signer { Task { await signer.close() } }
    (connection, relays, condition, page, isOpened) = (kept, kept?.relays, .asking, nil, false)
    signer = kept.map { RemoteSigner(account: account, connection: $0, environment: backend.signerEnvironment) }
    generation += 1
    guard let events = signer?.events else { return }
    Task { [weak self, generation] in
      for await event in events { self?.take(event, from: generation) }
    }
  }

  /// Connects and looks whether the signer is there: once, for the account shown.
  func open() {
    guard !isOpened, !isClosed, signer != nil else { return }
    isOpened = true
    Task { await check() }
  }

  /// Asks the signer whether it is there, and whether it still signs for this account.
  func check() async {
    guard let signer, !isChecking, !isClosed else { return }
    isChecking = true
    await signer.check()
    isChecking = false
  }

  /// The user's answer about the signer's page.
  func answer(_ page: SignerPage, open: Bool) async { await signer?.answer(page, open: open) }

  /// The account is left: whatever waits for the signer ends now.
  func close() async {
    isClosed = true
    await signer?.close()
  }

  private func take(_ event: SignerEvent, from source: Int) {
    // Nothing is saved for an account that was left: it may have been removed since.
    guard source == generation, !isClosed else { return }
    switch event {
    case .condition(let new): condition = new
    case .page(let new): page = new
    case .relays(let new):
      relays = new
      connection?.relays = new
      // One that cannot be saved is learned again the next time.
      if let connection { try? backend.connections.save(connection, for: account) }
    }
  }

  /// Runs what the user or a relay waits for, and says so when it takes a while.
  func whileWaiting<Value>(
    for waiter: Waiter = .user, _ work: () async throws -> Value
  ) async throws -> Value {
    waits[waiter, default: 0] += 1
    if waits[waiter] == 1 {
      let patience = waiter == .user ? patience : Self.relayPatience
      notices[waiter] = Task { [weak self] in
        try? await Task.sleep(for: patience)
        if !Task.isCancelled { self?.late.insert(waiter) }
      }
    }
    defer {
      waits[waiter, default: 1] -= 1
      if waits[waiter] == 0 {
        notices[waiter]?.cancel()
        late.remove(waiter)
      }
    }
    return try await work()
  }
}

extension SignerFailure {
  /// Why, in the words the user reads.
  var message: String {
    switch self {
    case .unreachable:
      String(localized: "The relays of your signer could not be reached. Check the connection and try again.")
    case .notRunning:
      String(
        localized: """
          Your signer on this iPhone does not answer. Open it and see whether it runs and whether its certificate is \
          trusted, then try again.
          """)
    case .notTaken: String(localized: "The relays of your signer did not take the request.")
    case .addressNotTaken:
      String(
        localized: """
          Your signer did not take this address. It may have been used already or be too old. Make a new one in your \
          signer.
          """)
    case .notListed:
      String(
        localized: """
          Your signer on this iPhone did not take the request. If Astrenza is no longer on its list, disconnect the \
          signer in Settings, under Private key or signer, and connect it again.
          """)
    case .silent:
      String(localized: "Your signer did not answer. Open it, see whether it waits for you, and try again.")
    case .tooLong:
      String(
        localized: """
          Your signer did not answer. What it was asked about is very long, such as a list of many people, and not \
          every signer and relay takes that.
          """)
    case .refused(let words?): String(localized: "Your signer refused: \(words)")
    case .refused(nil): String(localized: "Your signer refused.")
    case .otherAccount:
      String(
        localized: """
          Your signer signs for another account now, so what it signed was not used. Connect it again in \
          Settings, under Private key or signer.
          """)
    case .wrongAnswer: String(localized: "Your signer answered with something else than it was asked for.")
    case .unusablePage: String(localized: "Your signer wants a page opened that is not safe to open.")
    case .declined: String(localized: "The page of your signer was not opened, so it did not go on.")
    case .ended: String(localized: "Astrenza stopped waiting for your signer.")
    }
  }
}
