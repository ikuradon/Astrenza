/// Identifies one scheduling of a timer. Moving or cancelling the timer makes earlier tokens stale.
public struct TimerToken: Hashable, Sendable, CustomStringConvertible {
  public let value: UInt64

  public init(_ value: UInt64) {
    self.value = value
  }

  public var description: String { "#\(value)" }
}

/// The pending timers of a real timer driver (decision 0002, M2b-3 shell line): each scheduling gets a fresh token, and a
/// timer that fires is acted on only when its token is still the pending one. A wake-up that was moved (scheduled again
/// with a new deadline) or cancelled meanwhile is dropped, because a real sleeper cannot always be stopped in time; a
/// stale AUTH timeout, for example, must never reach the session.
public struct TimerTable<Key: Hashable & Sendable>: Sendable {
  public struct Entry: Hashable, Sendable {
    public let deadline: Instant
    public let token: TimerToken
  }

  private var pending: [Key: Entry] = [:]
  private var counter: UInt64 = 0

  public init() {}

  /// Schedules or moves `key`; returns the new token (any earlier token of `key` is now stale).
  @discardableResult
  public mutating func schedule(_ key: Key, at deadline: Instant) -> TimerToken {
    counter += 1
    let token = TimerToken(counter)
    pending[key] = Entry(deadline: deadline, token: token)
    return token
  }

  /// Cancels `key`; returns the token that is now stale, if it was pending.
  @discardableResult
  public mutating func cancel(_ key: Key) -> TimerToken? {
    pending.removeValue(forKey: key)?.token
  }

  /// A wake-up for `key` with `token` arrived. True, and the timer is no longer pending, only when `token` is the
  /// pending one; false for a timer that was moved or cancelled after this wake-up was armed.
  public mutating func fire(_ key: Key, token: TimerToken) -> Bool {
    guard pending[key]?.token == token else { return false }
    pending[key] = nil
    return true
  }

  public func entry(of key: Key) -> Entry? {
    pending[key]
  }

  public var pendingKeys: Set<Key> { Set(pending.keys) }

  public var isEmpty: Bool { pending.isEmpty }
}

/// Maps the monotonic clock onto Unix time and back, from one reading of both clocks. The shells persist wall-clock
/// times (a monotonic origin does not survive a relaunch) and convert them to `Instant` on restore (decision 0002,
/// M2b-3 shell line: persisted `learnedAt`).
public struct WallClockMapping: Hashable, Sendable {
  /// A monotonic instant and the Unix time in milliseconds read at the same moment.
  public let instant: Instant
  public let unixMilliseconds: Int64

  public init(instant: Instant, unixMilliseconds: Int64) {
    self.instant = instant
    self.unixMilliseconds = unixMilliseconds
  }

  /// The Unix time (milliseconds) of a monotonic instant.
  public func unixMilliseconds(of other: Instant) -> Int64 {
    unixMilliseconds &+ (other - instant).milliseconds
  }

  /// The monotonic instant of a Unix time (milliseconds). Times before the monotonic origin come out negative, which
  /// still orders and subtracts correctly.
  public func instant(ofUnixMilliseconds value: Int64) -> Instant {
    instant + .milliseconds(value &- unixMilliseconds)
  }
}
