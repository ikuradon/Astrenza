import NostrCrypto
import NostrKit
import RelayCore
import SignerCore

/// What a new connection to a remote signer gave: the account it signs for, and what has to be kept to ask it again.
/// Nothing is kept yet: the user has not seen the account.
public struct PairedSigner: Sendable {
  public let account: PublicKey
  public let connection: SignerConnection

  public init(account: PublicKey, connection: SignerConnection) {
    self.account = account
    self.connection = connection
  }
}

/// Makes one connection to a remote signer, with a key made for it: to a signer whose address the user pasted, or to
/// whichever one answers this app's code. Its owner closes it.
public final class SignerPairing: Sendable {
  /// The code for the signer to scan; nil when the user gave the signer's address.
  public let invitation: SignerInvitation?
  private let bunker: BunkerAddress?
  private let clientKey = SecretKey.random()
  private let relays: [RelayURL]
  private let link: SignerLink

  public init(_ bunker: BunkerAddress, environment: SignerEnvironment) {
    (self.bunker, invitation, relays) = (bunker, nil, bunker.relays)
    link = SignerLink(
      machine: SignerMachine(
        clientKey: clientKey, signer: bunker.signer, relays: bunker.relays, limits: environment.limits),
      clientKey: clientKey, relays: bunker.relays, isPairing: true, environment: environment)
  }

  /// `relays` are where this app waits for the signer (`SignerRelays.forInvitation`).
  public init(invitationOn relays: [RelayURL], environment: SignerEnvironment) {
    let invitation = SignerInvitation(client: clientKey.publicKey, relays: relays)
    (bunker, self.invitation, self.relays) = (nil, invitation, relays)
    link = SignerLink(
      machine: SignerMachine(clientKey: clientKey, invitation: invitation, limits: environment.limits),
      clientKey: clientKey, relays: relays, isPairing: true, environment: environment)
  }

  deinit {
    let link = link
    Task { await link.close() }
  }

  /// For one reader. It ends when the connection is closed.
  public var events: AsyncStream<SignerEvent> { link.events }

  /// Connects, waits for the signer, asks for its account and closes the connection. With an invitation it waits until
  /// a signer answers, or until the caller's task is cancelled.
  public func pair() async throws(SignerFailure) -> PairedSigner {
    let signer: PublicKey
    if let bunker {
      _ = try await link.ask(.connect(bunker.secret))
      signer = bunker.signer
    } else {
      guard let found = await link.foundSigner() else { throw .ended }
      signer = found
    }
    guard case .account(let account) = try await link.ask(.account) else { throw .wrongAnswer }
    await link.close()
    return PairedSigner(
      account: account, connection: SignerConnection(clientKey: clientKey, signer: signer, relays: relays))
  }

  public func answer(_ page: SignerPage, open: Bool) async {
    await link.answer(page, open: open)
  }

  public func close() async {
    await link.close()
  }
}
