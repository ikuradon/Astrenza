import AstrenzaCore
import Foundation

/// The monotonic clock the pool reads `now` from for every session input (decision 0002, R3). Production uses
/// `SystemMonotonicClock`; tests use a manual clock that moves only when told to.
public protocol MonotonicClock: Sendable {
  var now: Instant { get }
}

/// The wall clock. The pool passes the wall time with every session input (`unixTime`: the AUTH event's `created_at`)
/// and persists wall-clock times, never monotonic ones (decision 0002, M2b-3 shell lines).
public protocol WallClock: Sendable {
  var unixMilliseconds: Int64 { get }
}

extension WallClock {
  /// Whole Unix seconds (rounded down).
  public var unixSeconds: Int64 {
    let milliseconds = unixMilliseconds
    return milliseconds >= 0 ? milliseconds / 1000 : (milliseconds - 999) / 1000
  }
}

/// Monotonic time from `ContinuousClock`, which keeps counting while the device sleeps (a backoff or a learned limit's
/// lifetime is real elapsed time). Its origin is the first one of the process, and the same for all: the pings of every
/// pool's relays go out on its beats (`ConnectionConfig.pingInterval`).
public struct SystemMonotonicClock: MonotonicClock {
  private static let origin = ContinuousClock.now

  public init() {
    _ = Self.origin
  }

  public var now: Instant {
    let elapsed = Self.origin.duration(to: ContinuousClock.now).components
    return Instant(milliseconds: elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
  }
}

/// Unix time from `Date`.
public struct SystemWallClock: WallClock {
  public init() {}

  public var unixMilliseconds: Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
  }
}

/// One reading of both clocks, for converting persisted wall-clock times.
func clockMapping(_ monotonic: any MonotonicClock, _ wall: any WallClock) -> WallClockMapping {
  WallClockMapping(instant: monotonic.now, unixMilliseconds: wall.unixMilliseconds)
}
