import Foundation
import HTTPFetch
import NostrKit
import RelayCore
import RelayPool
import ZapCore

/// Why an address server led to no invoice.
public enum ZapServerFailure: Error, Hashable, Sendable {
  /// Not reached, or not in time.
  case unreachable
  /// What it says of the person is of no use here.
  case service(ZapServiceRefusal)
  /// The invoice is none this app hands on.
  case invoice(ZapInvoice.Refusal)
}

/// The servers behind people's lightning addresses. They are anybody's, as is what they answer: everything goes through
/// `PublicHTTPSLoader`, and an invoice comes out only as a `ZapInvoice`, which was checked.
public struct ZapServers: Sendable {
  private let loader: PublicHTTPSLoader

  /// Longer than the loader's usual time: a server asks its own wallet for the invoice.
  public init(userAgent: String = RelayPoolConfiguration(seed: 0).userAgent, meter: DataUseMeter? = nil) {
    self.init(loader: PublicHTTPSLoader(userAgent: userAgent, timeout: 20, meter: meter?.of(.addresses)))
  }

  package init(loader: PublicHTTPSLoader) {
    self.loader = loader
  }

  /// What the server says of the person behind `address`.
  public func service(of address: LightningAddress) async throws(ZapServerFailure) -> ZapService {
    let document = try await load(address.url)
    do { return try ZapService(document: document) } catch { throw .service(error) }
  }

  /// An invoice of `amount` millisatoshis for `request`, checked against both.
  public func invoice(
    for request: Event, amount: Int64, from service: ZapService, of address: LightningAddress,
    now: @Sendable () -> Int64
  ) async throws(ZapServerFailure) -> ZapInvoice {
    guard let url = service.invoiceURL(amount: amount, request: request, address: address) else {
      throw .service(.unreadable)
    }
    let answer = try await load(url)
    do {
      return try ZapInvoice(answer: answer, amount: amount, request: request, now: now())
    } catch {
      throw .invoice(error)
    }
  }

  /// Whether the server proves that an invoice of its own was paid (LUD-21). False says nothing.
  public func provesPaid(_ paymentHash: String, at url: URL) async -> Bool {
    guard let answer = try? await load(url) else { return false }
    return ZapInvoice.isPaid(verification: answer, paymentHash: paymentHash)
  }

  /// Some servers send their pages on to another name of theirs. Each target is checked like the first address.
  private func load(_ url: URL) async throws(ZapServerFailure) -> Data {
    do {
      return try await loader.load(url, accept: "application/json", maximumSize: Self.maximumSize, redirects: 2).body
    } catch .status(404) {
      throw .service(.refused(nil))
    } catch {
      throw .unreachable
    }
  }

  /// An answer may carry a picture of up to 136,536 characters (LUD-06), which is not looked at.
  private static let maximumSize = 256 * 1_024
}
