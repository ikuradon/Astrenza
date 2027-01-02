#if DEBUG
  import AlertCore
  import NostrCrypto
  import NostrKit
  import PushCore
  import StoreCore
  import Sync
  import SyncCore
  import TimelineSources
  import UIKit
  import UserNotifications

  extension FixtureAccountBackend {
    /// `-AstrenzaAccountFixture account-alerts`: two accounts, as in `account-two`, which know the relays they read on. The
    /// simulator has no scheduler for background work, so a look for news comes as soon as the app was left, and each
    /// brings both accounts a reply that was written just then.
    nonisolated static let looksWhenLeft = ProcessInfo.processInfo.arguments.contains("account-alerts")
    /// `-AstrenzaAccountFixture account-pushes`: the same accounts. Once the app was left, one notification of each sort
    /// comes as a push server's look: the simulator starts no extension without Apple.
    nonisolated static let showsPushesWhenLeft = ProcessInfo.processInfo.arguments.contains("account-pushes")
  }

  extension Alerts {
    func lookInFixture() async {
      guard FixtureAccountBackend.looksWhenLeft, way.looks else { return }
      let time = UIApplication.shared.beginBackgroundTask { self.endLook() }
      // The app follows its scene into the background a moment later.
      for _ in 0..<40 where isInFront() { try? await Task.sleep(for: .milliseconds(50)) }
      // What is written in the second the app was left is no news.
      try? await Task.sleep(for: .seconds(1))
      await wake()
      UIApplication.shared.endBackgroundTask(time)
    }

    func showPushesInFixture() async {
      guard FixtureAccountBackend.showsPushesWhenLeft, let account = backend.accounts.first else { return }
      let time = UIApplication.shared.beginBackgroundTask {}
      for (number, card) in Self.pushes(to: account).enumerated() {
        let content = UNMutableNotificationContent()
        content.show(card)
        let request = UNNotificationRequest(identifier: "push.\(number)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
      }
      UIApplication.shared.endBackgroundTask(time)
    }

    private static func pushes(to account: PublicKey) -> [PushCard] {
      func news(_ kind: AlertKind, _ name: String, _ text: String? = nil, satoshis: Int64 = 0) -> PushCard.Words {
        var alert = Alert(
          account: account, kind: kind, event: FixtureTimeline.stored[0].id, person: FixtureData.account, name: name,
          post: nil, text: text.flatMap { AlertText($0) }, at: 0)
        alert.satoshis = satoshis
        return .news(AlertNotice(alert))
      }
      let words: [PushCard.Words] = [
        .something, .ending(server: "push.example.com"), .activation, .test, .more(8), .muted, news(.reply, ""),
        news(.zap, "Example Person", satoshis: 2_100), news(.reaction, "Example Person"),
        news(
          .reply, "Example Person with a name that is a good deal longer", "A synthetic answer. It has two sentences."),
      ]
      let link = AlertLink(account: account)
      return [PushCard(news(.message, ""), link: link)]
        + words.map { PushCard($0, link: link, owner: "Example Reader") }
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
  }

  extension FixtureSync {
    /// Only a look for news asks a sync that was never launched.
    func bringNews(for spec: QuerySpec) {
      guard FixtureAccountBackend.looksWhenLeft, state.discovery.phase == .idle, let time = spec.until else { return }
      guard spec.tags["p"] == [account.hex], spec.kinds.contains(1) else { return }
      stored(FixtureTimeline.news(for: account, at: time))
    }

    /// Its store has them already.
    func tell(stored events: [Event]) {
      for subscriber in storedSubscribers { subscriber.yield(events) }
    }
  }
#endif
