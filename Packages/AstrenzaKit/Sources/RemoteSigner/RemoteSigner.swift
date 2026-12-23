import NostrCrypto
import NostrKit
import SignerCore

/// Signs for an account whose key is somewhere else (NIP-46), encrypts for it and reads what was encrypted for it, over
/// the connection that was made for it. It throws `SignerFailure`.
///
/// Whoever holds one closes it when the account is left: that ends every request. Nothing connects before the first.
public final class RemoteSigner: EventSigner, SelfDecrypter, MessageCipher {
  /// The account, not the signer's own key.
  public let publicKey: PublicKey
  public var mayTakeLong: Bool { true }
  private let link: SignerLink

  public init(account: PublicKey, connection: SignerConnection, environment: SignerEnvironment) {
    publicKey = account
    link = SignerLink(
      machine: SignerMachine(
        clientKey: connection.clientKey, signer: connection.signer, relays: connection.relays,
        limits: environment.limits),
      clientKey: connection.clientKey, relays: connection.relays, isPairing: false, environment: environment)
  }

  deinit {
    let link = link
    Task { await link.close() }
  }

  /// For one reader. It ends when the connection is closed.
  public var events: AsyncStream<SignerEvent> { link.events }

  public func sign(_ draft: EventDraft) async throws -> Event {
    guard case .signed(let event) = try await link.ask(.sign(draft)) else { throw SignerFailure.wrongAnswer }
    guard event.pubkey == publicKey else {
      await link.note(.fails(.otherAccount))
      throw SignerFailure.otherAccount
    }
    guard draft.isSigned(as: event, by: publicKey) else { throw SignerFailure.wrongAnswer }
    await link.note(.answers)
    // Written again from the signed fields: what came may carry others, which nobody signed.
    return Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content, sig: event.sig)
  }

  public func decryptOwn(_ payload: String) async throws -> String {
    guard case .text(let text) = try await link.ask(.decrypt(payload, from: publicKey)) else {
      throw SignerFailure.wrongAnswer
    }
    return text
  }

  public func encrypt(_ text: String, to person: PublicKey) async throws -> String {
    guard case .text(let payload) = try await link.ask(.encrypt(text, to: person)),
      (try? EncryptedText.checkNIP44(payload)) != nil
    else { throw SignerFailure.wrongAnswer }
    return payload
  }

  /// A `DecryptionError` is a verdict about this text alone; a `SignerFailure` says nothing about it.
  public func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
    // Anybody can send anything: the signer's user is not asked about what no key opens.
    try EncryptedText.check(payload)
    do {
      guard case .text(let text) = try await link.ask(.decrypt(payload, from: person)), !text.isEmpty else {
        throw SignerFailure.wrongAnswer
      }
      return text
    } catch let failure as SignerFailure where failure.saysUnreadable {
      throw DecryptionError.notReadByTheSigner
    }
  }

  /// Asks the signer which account it signs for, and then, which nobody waits for, where it wants to be asked from now
  /// on. What comes of it is in `events`.
  public func check() async {
    guard case .account(let account)? = try? await link.ask(.account) else { return }
    guard account == publicKey else { return await link.note(.fails(.otherAccount)) }
    await link.note(.answers)
    // Many signers do not know the question, which changes nothing.
    Task { [link] in
      if case .relays(let relays)? = try? await link.ask(.relays) { await link.use(relays) }
    }
  }

  /// The user's answer about a page the signer wants opened. The request goes on waiting when they agreed.
  public func answer(_ page: SignerPage, open: Bool) async {
    await link.answer(page, open: open)
  }

  public func close() async {
    await link.close()
  }
}
