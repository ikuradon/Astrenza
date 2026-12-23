import Foundation
import NostrKit
import Store
import Synchronization
import ZapCore

/// Groups of an account's settings, each under its name.
protocol AccountRecords: Sendable {
  func accountSettings(name: String, account: PublicKey) throws -> Data?
  func saveAccountSettings(_ value: Data, name: String, account: PublicKey) throws
}

extension GRDBStore: AccountRecords {}

/// What this device keeps of an account's zaps, in its store: the limit, the payments whose end is not known, and the
/// key that signs the receipts of the account's own address. Nothing of the wallet's connection but its public key.
struct ZapBook: Sendable {
  private struct Settings: Codable {
    var limit: Int64
  }

  private struct ReceiptKey: Codable {
    var page: String
    var key: String
  }

  let records: any AccountRecords
  let account: PublicKey

  private static let settings = "zaps"
  private static let payments = "zap-payments"
  private static let receiptKey = "zap-receipt-key"

  /// In satoshis; nil when none was chosen.
  func limit() throws -> Int64? { try read(Settings.self, Self.settings)?.limit }
  func save(limit: Int64) throws { try write(Settings(limit: limit), Self.settings) }

  func payments() throws -> [ZapPayment] { try read([ZapPayment].self, Self.payments) ?? [] }
  func save(_ payments: [ZapPayment]) throws { try write(payments, Self.payments) }

  /// The key the server of `address` named last.
  func receiptKey(of address: LightningAddress) throws -> PublicKey? {
    let kept = try read(ReceiptKey.self, Self.receiptKey)
    return kept?.page == address.lnurl ? kept.flatMap { PublicKey(hex: $0.key) } : nil
  }

  func save(receiptKey key: PublicKey, of address: LightningAddress) throws {
    try write(ReceiptKey(page: address.lnurl, key: key.hex), Self.receiptKey)
  }

  private func read<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value? {
    try records.accountSettings(name: name, account: account).map { try JSONDecoder().decode(type, from: $0) }
  }

  private func write(_ value: some Encodable, _ name: String) throws {
    try records.saveAccountSettings(try JSONEncoder().encode(value), name: name, account: account)
  }
}

/// Records that end with the app: the tests, and the UI tests' fixture account.
final class MemoryAccountRecords: AccountRecords {
  private let records = Mutex<[PublicKey: [String: Data]]>([:])

  func accountSettings(name: String, account: PublicKey) throws -> Data? { records.withLock { $0[account]?[name] } }
  func saveAccountSettings(_ value: Data, name: String, account: PublicKey) throws {
    records.withLock { $0[account, default: [:]][name] = value }
  }
  func removeAll(of account: PublicKey) { records.withLock { $0[account] = nil } }
  func all(of account: PublicKey) -> [String: Data] { records.withLock { $0[account] ?? [:] } }
}
