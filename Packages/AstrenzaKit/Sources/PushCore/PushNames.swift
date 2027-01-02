import AlertCore
import NostrKit

/// Who people are to the accounts that are registered at a push server: the app leaves it for the extension, which opens
/// no store (decision 0020). Nobody else is in it, and nothing anybody wrote.
public struct PushNames: Hashable, Sendable {
  public struct Account: Hashable, Sendable {
    /// Its name, where several accounts are told of.
    public var owner: String?
    /// As the app shows them to this account.
    public private(set) var names: [PublicKey: String]
    /// Whom it muted for good, in whatever way.
    public private(set) var muted: PushPeople
    /// Whose mute ends by itself, and when. The app may stay closed for days after it wrote this.
    public private(set) var mutedUntil: [PublicKey: Int64]
    /// Whom the private part of the account's list names, also those whose mute is paused here: it holds while that cannot
    /// be read.
    public private(set) var privately: PushPeople
    /// There was no room for everybody it muted. All of them who have a name here are known as muted, and of whoever has
    /// none it is not known (`mayBeMuted`).
    public private(set) var isCut: Bool

    /// `people`: with names, the most important ones first. `muted`: with the end of each mute, `Int64.max` for none.
    /// `isCut`: some of those it muted are missing already. `limit`: of `PushNames.limit(for:)`.
    public init(
      owner: String?, people: [(PublicKey, String)], muted: [PublicKey: Int64], privately: Set<PublicKey> = [],
      isCut: Bool = false, limit: Int = PushNames.limit(for: 1)
    ) {
      self.owner = owner
      let names = Dictionary(people.prefix(limit)) { first, _ in first }
      let room = PushNames.mutedForEachName * limit
      func kept(_ people: some Collection<PublicKey>) -> Set<PublicKey> {
        guard people.count > room else { return Set(people) }
        let (known, others) = (people.filter { names[$0] != nil }, people.filter { names[$0] == nil })
        return Set((known + others.sorted()).prefix(room))
      }
      let some = kept(muted.keys)
      self.names = names
      self.muted = PushPeople(some.filter { muted[$0] == .max })
      mutedUntil = muted.filter { $0.value != .max && some.contains($0.key) }
      self.privately = PushPeople(kept(privately))
      self.isCut = isCut || max(muted.count, privately.count) > room
    }

    public func isMuted(_ person: PublicKey, at now: Int64) -> Bool {
      mutedUntil[person].map { $0 > now } ?? muted.contains(person)
    }

    /// There was no room to say whether they are, and they may as well be somebody the account follows.
    public func mayBeMuted(_ person: PublicKey) -> Bool {
      isCut && names[person] == nil && mutedUntil[person] == nil && !muted.contains(person)
    }
  }

  /// How many people of each account have their names here. Beyond three accounts they share the room: iOS ends the
  /// extension at some 24 MB, and it reads the whole file (decision 0020, "Memory").
  public static func limit(for accounts: Int) -> Int { min(1_000, 3_000 / max(accounts, 1)) }

  /// So many more are known as muted, which takes a key and no name.
  static let mutedForEachName = 5

  public private(set) var accounts: [PublicKey: Account] = [:]

  public init(_ accounts: [PublicKey: Account] = [:]) { self.accounts = accounts }

  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) {
    self.accounts = self.accounts.filter { accounts.contains($0.key) }
  }
}

extension PushNames: Codable {
  fileprivate struct Kept: Codable {
    let owner: String?
    let names: [String: String]
    let muted: PushPeople
    let mutedUntil: [String: Int64]
    let privately: PushPeople
    let isCut: Bool
  }

  public init(from decoder: any Decoder) throws {
    for (account, kept) in try [String: Kept](from: decoder) {
      guard let account = PublicKey(hex: account) else { continue }
      accounts[account] = Account(kept)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    let kept = accounts.map { account, one in
      (
        account.hex,
        Kept(
          owner: one.owner, names: Self.written(one.names), muted: one.muted, mutedUntil: Self.written(one.mutedUntil),
          privately: one.privately, isCut: one.isCut)
      )
    }
    try Dictionary(uniqueKeysWithValues: kept).encode(to: encoder)
  }

  private static func written<Value>(_ people: [PublicKey: Value]) -> [String: Value] {
    Dictionary(uniqueKeysWithValues: people.map { ($0.key.hex, $0.value) })
  }

  fileprivate static func read<Value>(_ people: [String: Value]) -> [PublicKey: Value] {
    Dictionary(uniqueKeysWithValues: people.compactMap { key, value in PublicKey(hex: key).map { ($0, value) } })
  }
}

extension PushNames.Account {
  /// As it was written, with the room there was.
  fileprivate init(_ kept: PushNames.Kept) {
    (owner, names, isCut) = (kept.owner, PushNames.read(kept.names), kept.isCut)
    (muted, mutedUntil, privately) = (kept.muted, PushNames.read(kept.mutedUntil), kept.privately)
  }
}
