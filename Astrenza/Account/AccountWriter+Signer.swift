import AccountKeys
import NostrCrypto
import NostrKit
import SignerCore

/// What signs for the account: its key on this device, or a remote signer (docs/spec.md, "Signing in").
extension AccountWriter {
  enum Signing {
    case key
    case remote
  }

  var canWrite: Bool { signing != nil }

  /// Asks the Keychain again. An error is no answer (a launch on a locked device), so what was known stays; the app
  /// asks again whenever it comes to the front.
  func refreshKey() {
    guard let has = try? backend.keys.hasKey(for: account), (try? remote.refresh(isWanted: !has)) != nil else { return }
    let new: Signing? = has ? .key : remote.isConnected ? .remote : nil
    guard new != signing else { return }
    signing = new
    keyChanges += 1
  }

  /// Keeps the account's key or its connection to a signer, which must be this account's, and lets it write from now on.
  func keep(_ credential: SigningCredential) async throws(AccountKeyError) {
    try backend.keep(credential, for: account)
    await keyChanged()
  }

  func addKey(_ key: SecretKey) async throws(AccountKeyError) { try await keep(.key(key)) }

  /// Forgets the key, or the connection to the signer, and first the messages that were read with it: the account is
  /// read-only again. What was signed before is still sent.
  func removeKey() async throws(AccountKeyError) {
    await keyGoes?()
    do {
      try backend.forgetMessages(of: account)
      try backend.forgetCredentials(of: account)
    } catch {
      keyChanges += 1
      throw error
    }
    await keyChanged()
  }

  private func keyChanged() async {
    refreshKey()
    await handOverSigner()
    await readMutes { [mutes] in await mutes.keyChanged() }
  }

  /// The private part of the account's mute list. Nobody waits for a remote signer to decrypt it: it may never answer.
  private func readMutes(_ work: @escaping @MainActor () async -> Void) async {
    if signing == .remote { Task { await work() } } else { await work() }
  }

  /// The app came to the front: the Keychain that could not be asked on a locked device answers now.
  func appBecameActive() async {
    refreshKey()
    wallet.open()
    if canWrite != syncSigns { await handOverSigner() }
    await readMutes { [mutes] in await mutes.appBecameActive() }
  }

  /// The key before the signer: an account has only one of them.
  var signer: (any EventSigner)? {
    if let key = try? backend.keys.signer(for: account) { return key }
    return remote.signer
  }

  func handOverSigner() async {
    let signer = signer
    syncSigns = signer != nil
    await sync?.setSigner(signer.map { $0.mayTakeLong ? RelaySigner(signer: $0, remote: remote) : $0 })
    // Before anything is written: the first answer takes a few seconds, and Settings say whether it came.
    remote.open()
  }

  /// `draft` as the signer returned it: exactly that, by this account, or nothing is stored or sent. The one way to a
  /// signature for what the account writes.
  func signed(_ draft: EventDraft) async throws(WriteProblem) -> Event {
    guard let signer else { throw .readOnly }
    let event: Event
    do {
      event =
        signer.mayTakeLong
        ? try await remote.whileWaiting { try await signer.sign(draft) } : try await signer.sign(draft)
    } catch let failure as SignerFailure {
      throw .signer(failure)
    } catch {
      throw .notSigned
    }
    guard draft.isSigned(as: event, by: account) else { throw .notSigned }
    // The user stopped it while the signer still signed.
    guard !Task.isCancelled else { throw .signer(.ended) }
    return event
  }
}

/// The account's remote signer as its relays have it sign who reads and writes there (AUTH). Its user may have to say yes
/// first, and until then a relay keeps back what it has: the screens say what is waited for.
private struct RelaySigner: EventSigner {
  let signer: any EventSigner
  let remote: RemoteSignerModel

  var publicKey: PublicKey { signer.publicKey }
  var mayTakeLong: Bool { true }

  func sign(_ draft: EventDraft) async throws -> Event {
    try await remote.whileWaiting(for: .relay) { try await signer.sign(draft) }
  }
}
