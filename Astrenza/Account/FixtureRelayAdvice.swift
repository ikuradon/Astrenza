#if DEBUG
  import Foundation
  import SyncCore

  extension FixtureSync {
    /// What the sync of the account that writes in `account-writer-relays` would have noticed: one relay refuses its
    /// posts.
    func relayRecord() -> RelayRecord {
      var record = RelayRecord()
      guard ProcessInfo.processInfo.arguments.contains("account-writer-relays") else { return record }
      record.refusals = [FixtureData.relays[1]: .init(posts: 5, words: "restricted: members only")]
      return record
    }
  }
#endif
