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
    /// Whom it muted, in whatever way.
    public private(set) var muted: Set<PublicKey>

    /// `people`: with names, the most important ones first. `limit`: of `PushNames.limit(for:)`.
    public init(
      owner: String?, people: [(PublicKey, String)], muted: some Sequence<PublicKey>,
      limit: Int = PushNames.limit(for: 1)
    ) {
      self.owner = owner
      names = Dictionary(people.prefix(limit)) { first, _ in first }
      self.muted = Set(muted.prefix(2 * limit))
    }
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
    let muted: [String]
  }

  public init(from decoder: any Decoder) throws {
    for (account, kept) in try [String: Kept](from: decoder) {
      guard let account = PublicKey(hex: account) else { continue }
      accounts[account] = Account(
        owner: kept.owner, people: kept.names.compactMap { key, name in PublicKey(hex: key).map { ($0, name) } },
        muted: kept.muted.compactMap(PublicKey.init(hex:)))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    let kept = accounts.map { account, one in
      (
        account.hex,
        Kept(
          owner: one.owner, names: Dictionary(uniqueKeysWithValues: one.names.map { ($0.key.hex, $0.value) }),
          muted: one.muted.map(\.hex))
      )
    }
    try Dictionary(uniqueKeysWithValues: kept).encode(to: encoder)
  }
}
