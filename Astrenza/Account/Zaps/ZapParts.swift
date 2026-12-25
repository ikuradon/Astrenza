import AccountKeys
import Foundation
import NostrKit
import RemoteSigner
import WalletCore
import ZapCore
import Zaps

/// The servers behind people's lightning addresses. `ZapServers` is the production one.
protocol ZapAddressServers: Sendable {
  func service(of address: LightningAddress) async throws(ZapServerFailure) -> ZapService
  func invoice(
    for request: Event, amount: Int64, from service: ZapService, of address: LightningAddress,
    now: @Sendable () -> Int64
  ) async throws(ZapServerFailure) -> ZapInvoice
  func provesPaid(_ paymentHash: String, at url: URL) async -> Bool
}

extension ZapServers: ZapAddressServers {}

/// The user's wallet while it is connected. `Wallet` is the production one.
protocol ZapWallet: AnyObject, Sendable {
  var key: PublicKey { get }
  func information() async throws(WalletFailure) -> WalletInformation
  func pay(_ invoice: ZapInvoice) async -> PaymentOutcome
  func lookUp(_ payment: ZapPayment) async throws(WalletFailure) -> WalletFinding
  func close() async
}

extension Wallet: ZapWallet {}

/// What zaps need from outside the account's own store (`AccountBackend.zaps`).
struct ZapParts: Sendable {
  /// The accounts' connections to their wallets, in the Keychain (decision 0006).
  let connections: any WalletConnectionStore
  let servers: any ZapAddressServers
  let makeWallet: @Sendable (WalletConnection) -> any ZapWallet

  /// The production ones: `environment` is what a remote signer is reached with too.
  static func live(connections: any WalletConnectionStore, environment: SignerEnvironment) -> ZapParts {
    ZapParts(connections: connections, servers: ZapServers(meter: .app)) { Wallet($0, environment: environment) }
  }
}
