import Foundation
import NostrKit

/// A payment a wallet was asked for, written down before the wallet is, and struck out once it is known how it ended.
/// Whatever is found here at a launch was cut off: nobody knows yet whether it was paid, and it is never paid again.
public struct ZapPayment: Codable, Hashable, Sendable, Identifiable {
  public let paymentHash: String
  public let invoice: String
  /// In millisatoshis.
  public let amount: Int64
  public let startedAt: Int64
  /// When the invoice ends; unix seconds.
  public let expiresAt: Int64
  /// The address that says whether it was paid.
  public let verify: URL?
  private let recipientKey: String
  private let postID: String?
  private let walletKey: String

  public var id: String { paymentHash }

  public init(
    _ invoice: ZapInvoice, amount: Int64, recipient: PublicKey, post: EventID?, wallet: PublicKey, startedAt: Int64
  ) {
    paymentHash = invoice.bolt11.paymentHash
    self.invoice = invoice.bolt11.text
    self.amount = amount
    self.startedAt = startedAt
    expiresAt = invoice.bolt11.expiresAt
    verify = invoice.verify
    (recipientKey, postID, walletKey) = (recipient.hex, post?.hex, wallet.hex)
  }

  public var recipient: PublicKey? { PublicKey(hex: recipientKey) }
  public var post: EventID? { postID.flatMap(EventID.init(hex:)) }
  /// The wallet that was asked: no other one can say anything about it.
  public var wallet: PublicKey? { PublicKey(hex: walletKey) }
  public var satoshis: Int64 { amount / 1_000 }
}
