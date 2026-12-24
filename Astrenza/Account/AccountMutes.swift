import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import SignerCore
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

/// What `MuteModel` reads of an account: its settings, its stored list, and the list's private part with its key or its
/// remote signer.
struct AccountMutes: MuteSource {
  let account: PublicKey
  let backend: any AccountBackend
  var remote: RemoteSignerModel?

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
    if let key = try backend.keys.signer(for: account) { return try await key.decryptOwn(content) }
    do {
      return try await remote?.signer?.decryptOwn(content)
    } catch let failure as SignerFailure {
      switch failure {
      // Its user was not asked, or nobody waited for the answer.
      case .unreachable, .notRunning, .notTaken, .notListed, .ended: throw failure
      default: throw MuteReadingRefused()
      }
    }
  }
}
