#if DEBUG
  import Compose
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import SyncCore
  import TimelineSources

  extension FixtureTimeline {
    /// The relay list of the account that writes in `account-writer-relays`: one relay is gone, one refuses its posts, and
    /// it writes to more of them than others look at.
    static var longRelayList: Event? {
      let both = ["relay.example.com", "relay.example.org", "relay.example.net"].map { Tag(["r", "wss://\($0)"]) }
      let written = ["one", "two", "three"].map { Tag(["r", "wss://\($0).example.com", "write"]) }
      return try? FixtureData.writerKey.sign(
        EventDraft(kind: RelayLists.relayListKind, content: "", tags: both + written, createdAt: start))
    }
  }

  extension FixtureSync {
    /// What such an account's sync would have noticed.
    func relayRecord() -> RelayRecord {
      var record = RelayRecord()
      guard ProcessInfo.processInfo.arguments.contains("account-writer-relays") else { return record }
      record.silent = [FixtureData.relays[2]: 12 * 86_400]
      record.refusals = [FixtureData.relays[1]: .init(posts: 5, words: "restricted: members only")]
      let busy = RelayURL("wss://busy.example.com")
      record.offered = [busy]
      record.writers = Array(repeating: [busy], count: 41)
      return record
    }
  }
#endif
