#if DEBUG
  import NostrCrypto
  import NostrKit
  import StoreCore
  import Sync
  import SyncCore
  import TimelineSources
  import UIKit

  extension FixtureAccountBackend {
    /// `-AstrenzaAccountFixture account-alerts`: two accounts, as in `account-two`, which know the relays they read on. The
    /// simulator has no scheduler for background work, so a look for news comes as soon as the app was left, and each
    /// brings both accounts a reply that was written just then, and a new post of the first person they chose.
    nonisolated static let looksWhenLeft = ProcessInfo.processInfo.arguments.contains("account-alerts")
  }

  extension Alerts {
    func lookInFixture() async {
      guard FixtureAccountBackend.looksWhenLeft else { return }
      let time = UIApplication.shared.beginBackgroundTask { self.endLook() }
      // The app follows its scene into the background a moment later.
      for _ in 0..<40 where isInFront() { try? await Task.sleep(for: .milliseconds(50)) }
      // What is written in the second the app was left is no news.
      try? await Task.sleep(for: .seconds(1))
      await wake()
      UIApplication.shared.endBackgroundTask(time)
    }
  }

  extension FixtureTimeline {
    static func relayList(of account: PublicKey) -> Event? {
      let tags: [Tag] = FixtureData.relays.map { ["r", $0.string] }
      guard account == FixtureData.writerKey.publicKey else {
        return event(author: 1, at: start, kind: RelayLists.relayListKind, tags: tags, content: "")
      }
      return try? FixtureData.writerKey.sign(
        EventDraft(kind: RelayLists.relayListKind, content: "", tags: tags, createdAt: start))
    }

    /// What a look brings an account at `time`.
    fileprivate static func news(for account: PublicKey, at time: Int64) -> [Event] {
      let post = (stored + written).last { $0.pubkey == account && $0.kind == 1 && $0.tags.isEmpty }
      guard let post else { return [] }
      return [
        event(
          author: account == FixtureData.writerKey.publicKey ? 134 : 133, at: time, kind: 1,
          tags: [["e", post.id.hex, "", "root"], ["p", account.hex]],
          // The same text after each look would be folded as spam.
          content: "A synthetic reply that came while the app was away. Look \(time).")
      ]
    }

    fileprivate static func newPost(by people: [PublicKey], at time: Int64) -> [Event] {
      people.prefix(1).compactMap { Int($0.hex.suffix(8), radix: 16) }.map { number in
        event(
          author: number, at: time, kind: 1, tags: [], content: "A synthetic post that came while the app was away.")
      }
    }
  }

  extension FixtureSync {
    /// Only a look for news asks a sync that was never launched.
    func bringNews(for spec: QuerySpec) {
      guard FixtureAccountBackend.looksWhenLeft, state.discovery.phase == .idle, let time = spec.until else { return }
      if spec.tags["p"] == [account.hex], spec.kinds.contains(1) {
        stored(FixtureTimeline.news(for: account, at: time))
      } else if spec.kinds == [1] {
        stored(FixtureTimeline.newPost(by: spec.authors, at: time))
      }
    }

    /// Its store has them already.
    func tell(stored events: [Event]) {
      for subscriber in storedSubscribers { subscriber.yield(events) }
    }
  }
#endif
