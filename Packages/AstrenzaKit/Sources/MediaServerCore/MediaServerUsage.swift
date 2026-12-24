import Foundation

/// How much came through the server (`GET /v1/usage`), in bytes. Its days and months are those of UTC.
public struct MediaServerUsage: Hashable, Sendable {
  public struct Amount: Hashable, Sendable {
    public let sent: Int
    /// What the pictures that were sent would have weighed at their own sites.
    public let originals: Int
  }

  /// What the server tells the person it belongs to of everybody together.
  public struct Total: Hashable, Sendable {
    public let sentToday: Int
    public let sentThisMonth: Int
    /// Nil when it does not say.
    public let cache: Int?
  }

  public let today: Amount
  public let month: Amount
  /// What the server still sends today; nil: there is no limit.
  public let leftToday: Int?
  /// Nil for everybody but the owner of the server.
  public let total: Total?

  private struct Answer: Decodable {
    let today: Counted
    let month: Counted
    let left: Counted?
    let server: Server?
  }

  private struct Server: Decodable {
    let today: Counted
    let month: Counted
    let cache: Cache?
  }

  private struct Cache: Decodable {
    let bytes: Int?
  }

  private struct Counted: Decodable {
    let sent: Int?
    let fetched: Int?
    let originals: Int?

    var amount: Amount { Amount(sent: max(0, sent ?? 0), originals: max(0, originals ?? 0)) }
  }

  /// Nil when the answer is something else.
  public init?(_ body: Data) {
    guard let answer = try? JSONDecoder().decode(Answer.self, from: body) else { return nil }
    (today, month) = (answer.today.amount, answer.month.amount)
    // Without anything left to fetch, no new picture comes either.
    leftToday = answer.left.map { $0.fetched.map { $0 <= 0 } ?? false ? 0 : $0.amount.sent }
    total = answer.server.map {
      Total(
        sentToday: $0.today.amount.sent, sentThisMonth: $0.month.amount.sent, cache: $0.cache?.bytes.map { max(0, $0) })
    }
  }
}
