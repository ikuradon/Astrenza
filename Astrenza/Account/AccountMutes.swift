import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import Store
import StoreCore
import TimelineSources

/// Where the mutes made on this device stay, per account.
protocol DeviceMutes: Sendable {
  func muteItems(of account: PublicKey) throws -> Data?
  func saveMuteItems(_ items: Data, of account: PublicKey) throws
}

extension GRDBStore: DeviceMutes {
  private static let mutes = "mutes"

  func muteItems(of account: PublicKey) throws -> Data? { try accountSettings(name: Self.mutes, account: account) }

  func saveMuteItems(_ items: Data, of account: PublicKey) throws {
    try saveAccountSettings(items, name: Self.mutes, account: account)
  }
}

/// What `MuteModel` reads of an account: its settings, its stored list, and the key for the list's private part.
struct AccountMutes: MuteSource {
  let account: PublicKey
  let backend: any AccountBackend

  func items() async throws -> Data? {
    let (mutes, account) = (try backend.mutes(for: account), account)
    return try await Task.detached { try mutes.muteItems(of: account) }.value
  }

  func save(_ items: Data) throws { try backend.mutes(for: account).saveMuteItems(items, of: account) }

  func list() async throws -> Event? {
    let store = try backend.timelineStore(for: account)
    let filter = Filter(authors: [account], kinds: [MuteItem.listKind], limit: 1)
    return try await Task.detached { try store.events(matching: filter).first }.value
  }

  func decrypt(_ content: String) async throws -> String? {
    try await backend.keys.signer(for: account)?.decryptOwn(content)
  }
}
