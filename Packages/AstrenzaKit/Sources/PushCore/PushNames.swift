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
    /// Whom it muted, in whatever way, and when that ends by itself; `Int64.max`: never. The app may stay closed for days
    /// after it wrote this.
    public private(set) var muted: [PublicKey: Int64]
    /// Whom the private part of the account's list names, also those whose mute is paused here: it holds while that cannot
    /// be read.
    public private(set) var privately: Set<PublicKey>

    /// `people`: with names, the most important ones first. `limit`: of `PushNames.limit(for:)`.
    public init(
      owner: String?, people: [(PublicKey, String)], muted: [PublicKey: Int64], privately: Set<PublicKey> = [],
      limit: Int = PushNames.limit(for: 1)
    ) {
      self.owner = owner
      names = Dictionary(people.prefix(limit)) { first, _ in first }
      let some = muted.sorted { $0.key < $1.key }.prefix(2 * limit)
      self.muted = Dictionary(uniqueKeysWithValues: some.map { ($0.key, $0.value) })
      self.privately = Set(privately.sorted().prefix(2 * limit))
    }

    public func isMuted(_ person: PublicKey, at now: Int64) -> Bool { muted[person].map { $0 > now } ?? false }
  }

  /// How many people of each account have their names here, and twice as many are known as muted. Beyond three accounts
  /// they share the room: iOS ends the extension at some 24 MB, and it reads the whole file (decision 0020, "Memory").
  public static func limit(for accounts: Int) -> Int { min(1_000, 3_000 / max(accounts, 1)) }

  public private(set) var accounts: [PublicKey: Account] = [:]

  public init(_ accounts: [PublicKey: Account] = [:]) { self.accounts = accounts }

  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) {
    self.accounts = self.accounts.filter { accounts.contains($0.key) }
  }
}

extension PushNames: Codable {
  private struct Kept: Codable {
    let owner: String?
    let names: [String: String]
    let muted: [String: Int64]
    let privately: [String]?
  }

  public init(from decoder: any Decoder) throws {
    for (account, kept) in try [String: Kept](from: decoder) {
      guard let account = PublicKey(hex: account) else { continue }
      accounts[account] = Account(
        owner: kept.owner, people: kept.names.compactMap { key, name in PublicKey(hex: key).map { ($0, name) } },
        muted: Dictionary(kept.muted.compactMap { key, end in PublicKey(hex: key).map { ($0, end) } }) { max($0, $1) },
        privately: Set((kept.privately ?? []).compactMap(PublicKey.init(hex:))))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    let kept = accounts.map { account, one in
      (
        account.hex,
        Kept(
          owner: one.owner, names: Dictionary(uniqueKeysWithValues: one.names.map { ($0.key.hex, $0.value) }),
          muted: Dictionary(uniqueKeysWithValues: one.muted.map { ($0.key.hex, $0.value) }),
          privately: one.privately.map(\.hex).sorted())
      )
    }
    try Dictionary(uniqueKeysWithValues: kept).encode(to: encoder)
  }
}
