import AccountKeys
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
  /// What a remote signer read of the private part, sealed as messages are (`MessageVault`): it is asked once for each
  /// version, and a look for notifications, which never asks it, knows whom not to tell of.
  private struct PrivatePart: Codable {
    static let name = "mutes.private"
    /// As the list has it.
    let content: String
    let text: String
  }

  let account: PublicKey
  let backend: any AccountBackend
  /// Nil: nobody is asked, and what was read last counts, of an older list too.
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
    if let kept = try keptPart(), kept.content == content || remote == nil { return kept.text }
    do {
      guard let text = try await remote?.signer?.decryptOwn(content) else { return nil }
      try? keep(PrivatePart(content: content, text: text))
      return text
    } catch let failure as SignerFailure {
      switch failure {
      // Its user was not asked, or nobody waited for the answer.
      case .unreachable, .notRunning, .notTaken, .notListed, .ended: throw failure
      default: throw MuteReadingRefused()
      }
    }
  }

  /// Throws while the vault cannot be asked, as on a locked phone. A new vault, after the signer was disconnected once,
  /// opens nothing of the one before.
  private func keptPart() throws -> PrivatePart? {
    let name = PrivatePart.name
    guard let sealed = try backend.records(for: account).accountSettings(name: name, account: account) else {
      return nil
    }
    return try backend.vault(for: account).open(sealed, as: name).flatMap {
      try? JSONDecoder().decode(PrivatePart.self, from: $0)
    }
  }

  private func keep(_ part: PrivatePart) throws {
    let sealed = try backend.vault(for: account).seal(try JSONEncoder().encode(part), as: PrivatePart.name)
    try backend.records(for: account).saveAccountSettings(sealed, name: PrivatePart.name, account: account)
  }
}
