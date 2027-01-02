import NostrKit

/// Which events were shown as notifications, of all accounts. The app and the extension that opens pushes keep one each
/// in a file of their own and read each other's, so that nothing rings twice (decision 0020, "Told once").
public struct AlertLog: Hashable, Sendable {
  public struct Entry: Hashable, Sendable {
    public let account: PublicKey
    public let event: EventID
    /// The event's own date, and never later than `shownAt`, whatever a server says of it.
    public let date: Int64
    public let shownAt: Int64

    /// `date`: nil when it is not known.
    public init(account: PublicKey, event: EventID, date: Int64?, shownAt: Int64) {
      (self.account, self.event, self.shownAt) = (account, event, shownAt)
      self.date = min(date ?? shownAt, shownAt)
    }
  }

  /// The last shown one at the end.
  public private(set) var entries: [Entry] = []

  static let limit = 500
  static let age: Int64 = AlertBook.announcedAge

  public init() {}

  public mutating func note(_ entry: Entry) {
    entries.removeAll {
      ($0.account, $0.event) == (entry.account, entry.event) || $0.shownAt < entry.shownAt - Self.age
    }
    entries = entries.suffix(Self.limit - 1) + [entry]
  }

  /// When it was shown last.
  public func shownAt(_ event: EventID, to account: PublicKey) -> Int64? {
    entries.last { $0.event == event && $0.account == account }?.shownAt
  }

  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) {
    entries.removeAll { !accounts.contains($0.account) }
  }
}

extension AlertLog: Codable {
  private struct Kept: Codable { let account, event: String, date, shownAt: Int64 }

  public init(from decoder: any Decoder) throws {
    for kept in try [Kept](from: decoder).suffix(Self.limit) {
      guard let account = PublicKey(hex: kept.account), let event = EventID(hex: kept.event) else { continue }
      entries.append(Entry(account: account, event: event, date: kept.date, shownAt: kept.shownAt))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    try entries.map { Kept(account: $0.account.hex, event: $0.event.hex, date: $0.date, shownAt: $0.shownAt) }
      .encode(to: encoder)
  }
}

/// What the app tells the extension of its own notifications.
public struct AppAlertLog: Hashable, Sendable, Codable {
  /// What a look told of (decision 0017).
  public var told = AlertLog()
  /// What came by push while the app was in front, where nothing is shown: it still has to be told.
  public var hidden = AlertLog()

  public init() {}

  /// Whether a notification of it was before the user's eyes, by a look or, as `pushed` says, by a push.
  public func wasShown(_ event: EventID, to account: PublicKey, pushed: AlertLog) -> Bool {
    told.shownAt(event, to: account) != nil || unhidden(pushed).contains { $0.event == event && $0.account == account }
  }

  /// Those of `pushed` that were shown, and not kept back because the app was in front.
  public func unhidden(_ pushed: AlertLog) -> [AlertLog.Entry] {
    pushed.entries.filter { $0.shownAt > hidden.shownAt($0.event, to: $0.account) ?? .min }
  }

  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) {
    told.keepOnly(accounts)
    hidden.keepOnly(accounts)
  }
}
