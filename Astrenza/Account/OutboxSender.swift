import AccountKeys
import NostrCrypto
import NostrKit
import RelayPool
import RemoteSigner
import Sync

/// Sends what an account wrote while another one is shown: a sync that opens connections for its outbox only. Without
/// it a post would wait unseen for the account to be opened again, and be given up after three days.
@MainActor
final class OutboxSender {
  let account: PublicKey
  private let backend: any AccountBackend
  private let settings: SyncSettings
  private let sync: any AccountSync
  /// The account's remote signer, over a connection of this sender's own.
  private var remote: RemoteSigner?
  private var tasks: [Task<Void, Never>] = []
  /// Stops the sync; whoever stops it again waits for the same end.
  private var stopping: Task<Void, Never>?

  /// Only for an account on the list: making its sync would bring the store of one just removed back.
  init(account: PublicKey, backend: any AccountBackend) throws {
    guard backend.accounts.contains(account) else { throw AccountNotListed() }
    self.account = account
    self.backend = backend
    settings = backend.settings(for: account)
    sync = try backend.makeSync(account: account, settings: settings)
  }

  /// Returns when nothing is left to send but what no relay took or what needs an answer of the user, or after `stop()`.
  /// The sync has stopped by then.
  func run() async {
    guard stopping == nil else { return }
    await sync.setSigner(signer)
    tasks.append(await sync.follow(lifecycle: backend.lifecycle))
    let paths = backend.networkPaths()
    tasks.append(Task { [weak self] in for await path in paths { await self?.apply(path) } })
    await sync.sendOutbox()
    await stop()
  }

  /// Returns once the sync has stopped: only then may another one be made for the account.
  func stop() async {
    let stopping =
      stopping
      ?? Task { [sync, remote] in
        // First: the sync may wait for a signature.
        await remote?.close()
        await sync.stop()
      }
    self.stopping = stopping
    await stopping.value
    for task in tasks { task.cancel() }
    tasks = []
  }

  /// The account's signer. A Keychain that cannot be asked (a launch on a locked device) is asked again when a relay
  /// wants a signature: by then the app is in front.
  private var signer: (any EventSigner)? {
    do {
      if let key = try backend.keys.signer(for: account) { return key }
      remote = try backend.connections.connection(for: account).map {
        RemoteSigner(account: account, connection: $0, environment: backend.signerEnvironment)
      }
      return remote
    } catch {
      return LateSigner(
        publicKey: account, keys: backend.keys, connections: backend.connections,
        environment: backend.signerEnvironment)
    }
  }

  /// Mobile data mode first, as for the account shown (`AccountSession`).
  private func apply(_ path: NetworkPathStatus) async {
    if path.available {
      await sync.setMobileData(settings.mobileData(constrained: path.isConstrained, expensive: path.isExpensive))
    }
    await sync.setNetworkPath(path)
  }

  private struct LateSigner: EventSigner {
    let publicKey: PublicKey
    let keys: any AccountKeyStore
    let connections: any SignerConnectionStore
    let environment: SignerEnvironment

    func sign(_ draft: EventDraft) async throws -> Event {
      if let signer = try keys.signer(for: publicKey) { return try await signer.sign(draft) }
      guard let connection = try connections.connection(for: publicKey) else { throw AccountKeyError.noKey }
      let signer = RemoteSigner(account: publicKey, connection: connection, environment: environment)
      defer { Task { await signer.close() } }
      return try await signer.sign(draft)
    }
  }
}
