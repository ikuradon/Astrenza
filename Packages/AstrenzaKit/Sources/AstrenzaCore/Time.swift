/// A point in monotonic time, in milliseconds from an arbitrary origin (decision 0002, R3).
///
/// State machines never read a clock: they take an `Instant` as input and ask for timers by returning commands. The
/// shells map a real monotonic clock onto this type; tests use `ManualClock`.
public struct Instant: Hashable, Comparable, Sendable, CustomStringConvertible {
  public var milliseconds: Int64

  public init(milliseconds: Int64) {
    self.milliseconds = milliseconds
  }

  public static let zero = Instant(milliseconds: 0)

  public static func seconds(_ seconds: Int64) -> Instant {
    Instant(milliseconds: seconds * 1000)
  }

  public static func < (lhs: Instant, rhs: Instant) -> Bool {
    lhs.milliseconds < rhs.milliseconds
  }

  public static func + (lhs: Instant, rhs: Interval) -> Instant {
    Instant(milliseconds: lhs.milliseconds &+ rhs.milliseconds)
  }

  public static func - (lhs: Instant, rhs: Interval) -> Instant {
    Instant(milliseconds: lhs.milliseconds &- rhs.milliseconds)
  }

  /// The interval from `rhs` to `lhs` (negative when `lhs` is earlier).
  public static func - (lhs: Instant, rhs: Instant) -> Interval {
    Interval(milliseconds: lhs.milliseconds &- rhs.milliseconds)
  }

  public var description: String { "t=\(milliseconds)ms" }
}

/// A length of time in milliseconds. Integer arithmetic keeps seeded runs byte-identical on every platform.
public struct Interval: Hashable, Comparable, Sendable, CustomStringConvertible {
  public var milliseconds: Int64

  public init(milliseconds: Int64) {
    self.milliseconds = milliseconds
  }

  public static let zero = Interval(milliseconds: 0)

  public static func milliseconds(_ value: Int64) -> Interval { Interval(milliseconds: value) }
  public static func seconds(_ value: Int64) -> Interval { Interval(milliseconds: value * 1000) }
  public static func minutes(_ value: Int64) -> Interval { Interval(milliseconds: value * 60_000) }
  public static func hours(_ value: Int64) -> Interval { Interval(milliseconds: value * 3_600_000) }

  public static func < (lhs: Interval, rhs: Interval) -> Bool {
    lhs.milliseconds < rhs.milliseconds
  }

  public static func + (lhs: Interval, rhs: Interval) -> Interval {
    Interval(milliseconds: lhs.milliseconds &+ rhs.milliseconds)
  }

  public static func * (lhs: Interval, rhs: Int64) -> Interval {
    Interval(milliseconds: lhs.milliseconds &* rhs)
  }

  public var description: String { "\(milliseconds)ms" }
}

/// Where the shells schedule the timers that state machines ask for (R3). A timer is named by a key; scheduling a key
/// that is already pending moves it. Production drives this from a real clock (the `RelayPool` shell); tests use
/// `ManualClock` and fire timers by hand.
public protocol TimerDriver<Key> {
  associatedtype Key: Hashable & Sendable

  var now: Instant { get }
  mutating func schedule(_ key: Key, at deadline: Instant)
  mutating func cancel(_ key: Key)
}

/// A clock that moves only when told to. Timers fire in deadline order, and timers with the same deadline in the order
/// they were scheduled, so a run is reproducible.
public struct ManualClock<Key: Hashable & Sendable>: TimerDriver, Sendable {
  public private(set) var now: Instant
  private var pending: [Key: (deadline: Instant, sequence: UInt64)] = [:]
  private var sequence: UInt64 = 0

  public init(now: Instant = .zero) {
    self.now = now
  }

  public mutating func schedule(_ key: Key, at deadline: Instant) {
    sequence += 1
    pending[key] = (deadline, sequence)
  }

  public mutating func cancel(_ key: Key) {
    pending[key] = nil
  }

  /// The deadline of the earliest pending timer.
  public var nextDeadline: Instant? {
    pending.values.map(\.deadline).min()
  }

  public var pendingKeys: Set<Key> { Set(pending.keys) }

  public func deadline(of key: Key) -> Instant? {
    pending[key]?.deadline
  }

  /// Removes and returns the earliest timer due at or before `limit`, moving `now` to its deadline (never backwards).
  public mutating func popNext(notAfter limit: Instant) -> Key? {
    guard
      let (key, entry) = pending.min(by: {
        ($0.value.deadline, $0.value.sequence) < ($1.value.deadline, $1.value.sequence)
      }),
      entry.deadline <= limit
    else { return nil }
    pending[key] = nil
    now = max(now, entry.deadline)
    return key
  }

  /// Fires every timer due at or before `instant`, in order, and moves `now` there.
  public mutating func advance(to instant: Instant) -> [Key] {
    var fired: [Key] = []
    while let key = popNext(notAfter: instant) { fired.append(key) }
    now = max(now, instant)
    return fired
  }

  public mutating func advance(by interval: Interval) -> [Key] {
    advance(to: now + interval)
  }
}

/// A deterministic random number generator (SplitMix64) for jitter and seeded scenarios. State machines own one as part
/// of their state, so the same seed gives the same delays.
public struct SeededRandom: RandomNumberGenerator, Hashable, Sendable {
  private var state: UInt64

  public init(seed: UInt64) {
    state = seed
  }

  public mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  /// An integer in `range`, by integer arithmetic only (the modulo bias of a 64-bit draw is negligible here).
  public mutating func int64(in range: ClosedRange<Int64>) -> Int64 {
    let width = UInt64(bitPattern: range.upperBound &- range.lowerBound) &+ 1
    guard width != 0 else { return Int64(bitPattern: next()) }
    return range.lowerBound &+ Int64(bitPattern: next() % width)
  }

  /// An independent generator derived from this one's state and a salt, without advancing this one.
  public func fork(_ salt: UInt64) -> SeededRandom {
    var mixer = SeededRandom(seed: state ^ (salt &* 0xD6E8_FEB8_6659_FD93))
    return SeededRandom(seed: mixer.next())
  }
}
