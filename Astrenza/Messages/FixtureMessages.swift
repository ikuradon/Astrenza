#if DEBUG
  import AccountKeys
  import Compose
  import Foundation
  import NostrCrypto
  import NostrKit
  import Store
  import StoreCore

  /// The direct messages of the fixture account that writes (`-AstrenzaAccountFixture account-writer-messages`): a long
  /// conversation with one person who answers whatever reaches them, a group, and a stranger's. Everybody's key is made
  /// up at the launch, but for one: the number 2, which everybody knows, since a message of the old kind is written out
  /// for it.
  final class FixtureMessages: Sendable {
    static let friendNsec = "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqpqptcfk2"
    static let friendName = "Example Friend"
    /// In the long conversation: more than two pages of it (`ConversationModel.page`).
    static let count = 90
    /// The stranger's: more than a bubble shows (`MessageText.start`).
    static let longText =
      (1...60).map { "Synthetic sentence \($0) of a long message." }.joined(separator: " ") + " The end of it."

    let store: GRDBStore
    let vaults = InMemoryVaultStore()
    let friend = FixtureData.fixed(SecretKey(nsec: friendNsec))
    private let colleagues = [SecretKey.oneTime(), SecretKey.oneTime()]
    private let stranger = SecretKey.oneTime()
    private let account = FixtureData.writerKey.publicKey

    init?(now: Int64 = Int64(Date.now.timeIntervalSince1970)) {
      guard let store = try? GRDBStore() else { return nil }
      self.store = store
      guard let events = try? friendly(now) + others(now) else { return nil }
      _ = try? store.insert(events.compactMap { VerifiedEvent(verifying: $0) }, from: nil)
    }

    /// What everybody calls themselves, and the relays the account reads from: it has none for messages yet.
    func records() -> [Event] {
      let names = [
        (friend, Self.friendName), (colleagues[0], "Example Colleague One"), (colleagues[1], "Example Colleague Two"),
        (stranger, "Example Stranger"),
      ]
      let profiles = names.map { key, name in
        (key, EventDraft(kind: 0, content: #"{"name":"\#(name)"}"#, createdAt: FixtureTimeline.start))
      }
      let relays = EventDraft(
        kind: 10_002, content: "", tags: FixtureData.relays.map { ["r", $0.string] }, createdAt: FixtureTimeline.start)
      return (profiles + [(FixtureData.writerKey, relays)]).compactMap { key, draft in try? key.sign(draft) }
    }

    /// Everybody here takes messages; nobody else does.
    func takesMessages(_ person: PublicKey) -> Bool {
      ([friend, stranger] + colleagues).contains { $0.publicKey == person }
    }

    /// A message of the friend that reaches the account now.
    func fromFriend(_ text: String) throws -> [Event] {
      let wraps = [try wrap(text, from: friend, at: Int64(Date.now.timeIntervalSince1970))]
      _ = try store.insert(wraps.compactMap { VerifiedEvent(verifying: $0) }, from: nil)
      return wraps
    }

    // MARK: - What is there at the launch

    /// Newest an hour ago, one every two hours before it, the first one of the old kind.
    private func friendly(_ now: Int64) throws -> [Event] {
      let special = [
        Self.count - 3: "More at https://www.example.com/articles/a-long-path and https://media.example.com/a.jpg",
        Self.count - 2: "Thanks! \((try? NostrURI.uri(for: .npub(friend.publicKey))) ?? "") reads it tonight.",
      ]
      let old = try friend.sign(
        EventDraft(
          kind: 4,
          content: "f+Gg9PUeIj8XSp1KDadNuP4ZTkjwujMO/mf19sfWVU8eAes6jGDklD2yIyryING9?iv=AAECAwQFBgcICQoLDA0ODw==",
          tags: [["p", account.hex]], createdAt: now - 3_600 - Int64(Self.count) * 7_200))
      let wraps = try (1...Self.count).map { number in
        let words = (0..<(3 + number * 7 % 23)).map { "word\($0 + 1)" }.joined(separator: " ")
        // Two of one side in a row now and then.
        let isOwn = number % 5 == 1 || number % 5 == 3
        return try wrap(
          special[number] ?? "Synthetic message \(number): \(words)", from: isOwn ? FixtureData.writerKey : friend,
          at: now - 3_600 - Int64(Self.count - number) * 7_200)
      }
      return [old] + wraps
    }

    private func others(_ now: Int64) throws -> [Event] {
      let group = colleagues.map(\.publicKey)
      return [
        try wrap("Shall we meet at noon?", from: FixtureData.writerKey, to: group, at: now - 90_000),
        try wrap("Noon is fine.", from: colleagues[0], to: [group[1], account], at: now - 89_000),
        try wrap(
          "Fine with me too.", from: colleagues[1], to: [group[0], account], at: now - 88_000,
          subject: "Synthetic lunch"),
        try wrap(Self.longText, from: stranger, at: now - 7_100),
        try wrap("Hello from a synthetic stranger.", from: stranger, at: now - 7_000),
      ]
    }

    /// The copy of a message that reaches the account.
    private func wrap(
      _ text: String, from writer: SecretKey, to people: [PublicKey] = [], at time: Int64, subject: String? = nil
    ) throws -> Event {
      let other = writer.publicKey == account ? friend.publicKey : account
      let conversation = Conversation(people.isEmpty ? [other] : people, without: writer.publicKey)
      let plain = try DirectMessage(text, to: conversation, by: writer.publicKey, createdAt: time).event
      // The app itself gives no group a name.
      let message = try DirectMessage(
        UnsignedEvent(
          pubkey: plain.pubkey, createdAt: plain.createdAt, kind: plain.kind,
          tags: plain.tags + (subject.map { [["subject", $0]] } ?? []), content: plain.content),
        for: account)
      let seal = try writer.sign(
        EventDraft(
          kind: GiftWrap.sealKind, content: try writer.encryptNIP44(message.json, to: account), createdAt: time))
      return try GiftWrap.wrap(seal, for: account, now: time)
    }
  }
#endif
