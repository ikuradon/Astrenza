import AstrenzaCore
import NostrKit
import RemoteSigner
import WalletCore
import ZapCore

/// The user's own wallet over the connection it gave this app (Nostr Wallet Connect, NIP-47).
///
/// Whoever holds one closes it when the account is left or the wallet disconnected: that ends every request. Nothing
/// connects before the first.
public final class Wallet: Sendable {
  /// The wallet's key for this connection.
  public let key: PublicKey
  private let link: WalletLink

  public init(_ connection: WalletConnection, environment: SignerEnvironment, limits: WalletLimits = WalletLimits()) {
    key = connection.wallet
    link = WalletLink(connection: connection, environment: environment, limits: limits)
  }

  deinit {
    let link = link
    Task { await link.close() }
  }

  public func information() async throws(WalletFailure) -> WalletInformation {
    guard case .information(let information) = try await link.ask(.information).get() else {
      throw WalletFailure(.unreadable, mayHaveArrived: true)
    }
    return information
  }

  /// Asks the wallet to pay, once: the request is never sent again, whatever becomes of it. Call it only with a payment
  /// that was written down before, and never twice for one.
  public func pay(_ invoice: ZapInvoice) async -> PaymentOutcome {
    PaymentOutcome(await link.ask(.pay(invoice)))
  }

  /// What the wallet knows of a payment it was asked for.
  public func lookUp(_ payment: ZapPayment) async throws(WalletFailure) -> WalletFinding {
    guard case .found(let finding) = try await link.ask(.lookUp(payment)).get() else {
      throw WalletFailure(.unreadable, mayHaveArrived: true)
    }
    return finding
  }

  public func close() async {
    await link.close()
  }
}
