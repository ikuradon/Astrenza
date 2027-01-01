import Foundation
import HomeTimeline
import NostrKit
import TimelineSources

extension PetnamesModel {
  /// In the account's store: it is in no backup, and goes with the account.
  convenience init(of account: PublicKey, backend: any AccountBackend) {
    let name = "petnames"
    self.init(
      read: {
        let records = try backend.records(for: account)
        return try await Task.detached { try records.accountSettings(name: name, account: account) }.value
      },
      save: { try backend.records(for: account).saveAccountSettings($0, name: name, account: account) })
  }
}

extension AccountBackend {
  /// The names of an account whose session is not open.
  func petnames(of account: PublicKey) async -> Petnames {
    let names = PetnamesModel(of: account, backend: self)
    await names.load()
    return names.names
  }
}
