#if DEBUG
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import StoreCore

  /// What `account-writer-rows` shows on top of the other posts: names, addresses, ages and buttons of every sort. The
  /// ages count from the launch, so they are the same on every day.
  extension FixtureTimeline {
    /// The one with a display name, a name and an address that is theirs.
    private static let haru = 101
    /// Long names, and an address that is somebody else's.
    private static let mio = 102
    /// Nobody knows their profile.
    private static let unknown = 103
    /// A name only: no address, and no zaps.
    private static let sora = 104

    /// The accounts the address servers name.
    static let addressed = ["haru@example.com": haru, "mio@a-long-host-name.example.org": haru]

    static func rows(now: Int64) -> [Event] {
      let shown = event(
        author: haru, at: now - 26 * 3_600, kind: 1, tags: [], content: "Post by Haru that Sora reposted.")
      let own = EventDraft(
        kind: 1, content: "Rows: a post of the account's own.", tags: [], createdAt: now - 3 * 3_600)
      return profiles + [
        event(author: haru, at: now - 20, kind: 1, tags: [], content: "Rows: a new post."),
        event(author: mio, at: now - 190, kind: 1, tags: [], content: "Rows: a post by somebody with long names."),
        event(author: unknown, at: now - 1_500, kind: 1, tags: [], content: "Rows: a post by nobody known."),
        event(author: sora, at: now - 2 * 3_600, kind: 1, tags: [], content: "Rows: a post without zaps."),
        event(
          author: sora, at: now - 4 * 3_600, kind: 6, tags: [["e", shown.id.hex], ["p", shown.pubkey.hex]], content: ""),
        event(
          author: haru, at: now - 5 * 3_600, kind: 1, tags: [["q", shown.id.hex]], content: "Rows: a post with a quote."
        ),
        event(
          author: mio, at: now - 30 * 3_600, kind: 1, tags: [],
          content: "川沿いを散歩しました。今日はとてもいい天気で、桜も咲いていました。"),
        shown,
      ] + [try? FixtureData.writerKey.sign(own)].compactMap(\.self)
    }

    /// What a relay that takes no posts of the account says.
    static let refusal = "blocked: only members may write to this relay"

    /// How the account's own post of `rows` went out: one relay took it, one refused it, and one wanted a
    /// login the user does not allow.
    static func delivered(by account: PublicKey, in store: FixtureEventStore) -> [EventID: Delivery] {
      let own = (try? store.events(matching: Filter(authors: [account], kinds: [1])))?.first {
        $0.content.hasPrefix("Rows:")
      }
      guard let own else { return [:] }
      let relays = [
        OutboxRelay(relay: FixtureData.relays[0], progress: .taken),
        OutboxRelay(relay: FixtureData.relays[1], progress: .refused, reason: refusal),
        OutboxRelay(
          relay: FixtureData.relays[2], progress: .refused, reason: "auth-required: AUTH declined by the user"),
      ]
      return [own.id: Delivery(id: own.id, relays: relays, endedAt: own.createdAt)]
    }

    private static let profiles = [
      event(
        author: haru, at: start, kind: 0, tags: [],
        content: """
          {"name":"haru","display_name":"Haru Example","nip05":"haru@example.com","lud16":"haru@example.com",
          "about":"Walks along the river, bread, boats and old maps.\\nWrites in the morning."}
          """),
      event(
        author: haru, at: start, kind: 3,
        tags: [["p", FixtureData.writerKey.publicKey.hex], ["p", FixtureData.key(sora).hex]], content: ""),
      event(
        author: mio, at: start, kind: 0, tags: [],
        content: """
          {"name":"mio_who_writes_a_lot","display_name":"Mio, whose display name is longer than a row is wide",
          "nip05":"mio@a-long-host-name.example.org","lud16":"mio@example.com"}
          """),
      event(author: sora, at: start, kind: 0, tags: [], content: #"{"name":"sora"}"#),
    ]

    /// The second account that signs in `account-writer-rows` and `account-writer-composer-two`.
    static let secondWriter = [
      try? FixtureSigner.own.sign(
        EventDraft(kind: 0, content: #"{"name":"Second Example"}"#, tags: [], createdAt: start))
    ].compactMap(\.self)
  }
#endif
