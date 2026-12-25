import Foundation
import NostrKit
import Observation
import RelayCore
import RemoteSigner
import SignerCore
import Sync

/// Connecting a remote signer (docs/spec.md, "Signing in"): the code it scans, or its own address. It keeps nothing:
/// what a signer answered goes to `connected`, which says why it was not taken, or nil.
@MainActor @Observable
final class SignerPairingModel: Identifiable {
  /// The code's address; nil while a signer's own address is tried.
  private(set) var address: String?
  /// The signer's own address is tried.
  private(set) var isConnecting = false
  /// Where the app waits for the signer.
  private(set) var relays: [RelayURL] = []
  /// The page the signer wants opened, to ask the user about.
  private(set) var page: SignerPage?
  /// The app was behind another one while nobody had answered the code. The system keeps the connection open for some
  /// seconds only, and relays do not keep the answer of a signer that took longer; the same code works again.
  private(set) var mayHaveMissedAnswer = false
  /// Why the last try connected nothing. It never repeats an address.
  private(set) var problem: String?
  /// A signer was taken: the screen closes.
  private(set) var isDone = false
  /// The signer's own address, as typed or pasted.
  var bunker = "" {
    didSet { if !bunker.isEmpty { problem = nil } }
  }
  @ObservationIgnored private let backend: any AccountBackend
  @ObservationIgnored private let connected: (PairedSigner) async -> String?
  @ObservationIgnored private var wasBehind = false
  @ObservationIgnored private var pairing: SignerPairing?
  @ObservationIgnored private var task: Task<Void, Never>?

  init(backend: any AccountBackend, connected: @escaping (PairedSigner) async -> String? = { _ in nil }) {
    self.backend = backend
    self.connected = connected
  }

  /// The screen is open: shows a code, and waits for whoever scans it. A code whose signer then failed is replaced, since
  /// its secret was used.
  func start() {
    guard task == nil, !isDone else { return }
    run { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        if let paired = await waitForSigner(), await take(paired) { return }
      }
    }
  }

  /// Connects to the signer whose address was typed, in place of waiting for one.
  func connect() {
    let text = bunker
    bunker = ""
    let bunker: BunkerAddress
    do {
      bunker = try BunkerAddress(text)
    } catch {
      problem = Self.message(error)
      return
    }
    (address, isConnecting) = (nil, true)
    run { [weak self] in
      guard let self else { return }
      do throws(SignerFailure) {
        if await take(try await pair(bunker)) { return }
      } catch {
        if !Task.isCancelled { problem = error.message }
      }
      guard !Task.isCancelled else { return }
      (task, isConnecting) = (nil, false)
      start()
    }
  }

  /// The app is behind another one, or in front again.
  func moved(toBackground isBehind: Bool) {
    if isBehind { wasBehind = address != nil } else if wasBehind { mayHaveMissedAnswer = address != nil }
  }

  /// Nobody waits any more: the screen closed, or the entry changed.
  func stop() {
    task?.cancel()
    (task, address, isConnecting) = (nil, nil, false)
    if let pairing { Task { await pairing.close() } }
  }

  func answer(_ page: SignerPage, open: Bool) async { await pairing?.answer(page, open: open) }

  /// The code's address for an app on this phone that takes such ones.
  var addressForApp: URL? { address.flatMap { URL(string: $0) }.flatMap { backend.signerApp.canOpen($0) ? $0 : nil } }

  func openApp() { if let addressForApp { backend.signerApp.open(addressForApp) } }

  /// Runs one pairing with the signer whose address this is. The entry field uses it on its own.
  func pair(_ bunker: BunkerAddress) async throws(SignerFailure) -> PairedSigner {
    try await pair(SignerPairing(bunker, environment: backend.signerEnvironment))
  }

  private func waitForSigner() async -> PairedSigner? {
    relays = SignerRelays.forInvitation(bootstrap: SyncSettings().bootstrapRelays)
    let pairing = SignerPairing(invitationOn: relays, environment: backend.signerEnvironment)
    (address, wasBehind, mayHaveMissedAnswer) = (pairing.invitation?.address, false, false)
    do throws(SignerFailure) {
      return try await pair(pairing)
    } catch {
      if !Task.isCancelled { problem = error.message }
      return nil
    }
  }

  private func pair(_ pairing: SignerPairing) async throws(SignerFailure) -> PairedSigner {
    self.pairing = pairing
    let pages = Task { [weak self] in
      for await case .page(let page) in pairing.events { self?.page = page }
    }
    defer {
      pages.cancel()
      if self.pairing === pairing { (self.pairing, page) = (nil, nil) }
      Task { await pairing.close() }
    }
    return try await pairing.pair()
  }

  private func take(_ paired: PairedSigner) async -> Bool {
    guard !Task.isCancelled else { return false }
    problem = await connected(paired)
    isDone = problem == nil
    return isDone
  }

  private func run(_ work: @escaping @MainActor () async -> Void) {
    task?.cancel()
    task = Task { await work() }
  }

  nonisolated static func message(_ refusal: BunkerAddress.Refusal) -> String {
    switch refusal {
    case .notAnAddress:
      String(localized: "This is not the address of a signer. It starts with bunker:// and comes from your signer.")
    case .noRelay:
      String(
        localized: """
          This address names no relay that Astrenza may use. It needs one that starts with wss://, on the internet or \
          on this iPhone.
          """)
    }
  }
}
