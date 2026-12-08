import AstrenzaCore
import RelayPool
import Synchronization

/// A monotonic clock that moves only when told to (decision 0002, R3).
public final class ManualMonotonicClock: MonotonicClock, Sendable {
  private let instant: Mutex<Instant>

  public init(now: Instant = .zero) {
    instant = Mutex(now)
  }

  public var now: Instant { instant.withLock { $0 } }

  /// Moves the clock to `instant`, never backwards.
  public func move(to target: Instant) {
    instant.withLock { $0 = max($0, target) }
  }
}

/// A wall clock that follows a manual monotonic clock from a starting Unix time, and can jump (as a user changing the
/// device time would) without moving the monotonic clock.
public final class ManualWallClock: WallClock, Sendable {
  private let monotonic: ManualMonotonicClock
  private let offset: Mutex<Int64>

  /// `unixMillisecondsAtZero` is the wall time when the monotonic clock reads zero.
  public init(following monotonic: ManualMonotonicClock, unixMillisecondsAtZero: Int64 = 1_700_000_000_000) {
    self.monotonic = monotonic
    offset = Mutex(unixMillisecondsAtZero)
  }

  public var unixMilliseconds: Int64 { offset.withLock { $0 } + monotonic.now.milliseconds }

  public func jump(by interval: Interval) {
    offset.withLock { $0 += interval.milliseconds }
  }
}

/// A timer host fired by hand. By default it also fires wake-ups that were cancelled, as a real sleeper may when the
/// cancel comes too late: the driver must drop them (decision 0002, M2b-3 shell line).
public final class ManualTimerHost: TimerHost, Sendable {
  struct Armed: Sendable {
    let sequence: Int
    let deadline: Instant
    let fire: @Sendable () async -> Void
    var cancelled = false
  }

  struct State: Sendable {
    var armed: [Armed] = []
    var sequence = 0
    var firesCancelledTimers = true
  }

  private let clock: ManualMonotonicClock
  private let state = Mutex(State())

  public init(clock: ManualMonotonicClock) {
    self.clock = clock
  }

  /// Whether cancelled wake-ups still fire (default true).
  public var firesCancelledTimers: Bool {
    get { state.withLock { $0.firesCancelledTimers } }
    set { state.withLock { $0.firesCancelledTimers = newValue } }
  }

  public func arm(at deadline: Instant, _ fire: @escaping @Sendable () async -> Void) -> any TimerHandle {
    let sequence = state.withLock { state in
      state.sequence += 1
      state.armed.append(Armed(sequence: state.sequence, deadline: deadline, fire: fire))
      return state.sequence
    }
    return ManualTimerHandle(host: self, sequence: sequence)
  }

  func cancel(_ sequence: Int) {
    state.withLock { state in
      guard let index = state.armed.firstIndex(where: { $0.sequence == sequence }) else { return }
      state.armed[index].cancelled = true
    }
  }

  /// Wake-ups armed and not yet fired or cancelled.
  public var liveCount: Int { state.withLock { $0.armed.count { !$0.cancelled } } }

  /// The earliest deadline of a live wake-up.
  public var nextDeadline: Instant? { state.withLock { $0.armed.filter { !$0.cancelled }.map(\.deadline).min() } }

  /// The earliest deadline of a wake-up that `advance` would fire (cancelled ones too, unless turned off).
  public var nextFiringDeadline: Instant? {
    state.withLock { state in
      state.armed.filter { state.firesCancelledTimers || !$0.cancelled }.map(\.deadline).min()
    }
  }

  /// Fires every wake-up due at or before `target` in deadline order (then arming order), moving the clock to each
  /// deadline first and awaiting each callback; wake-ups armed meanwhile join in. Leaves the clock at `target`.
  public func advance(to target: Instant) async {
    while let next = takeNext(notAfter: target) {
      clock.move(to: next.deadline)
      await next.fire()
    }
    clock.move(to: target)
  }

  public func advance(by interval: Interval) async {
    await advance(to: clock.now + interval)
  }

  private func takeNext(notAfter target: Instant) -> Armed? {
    state.withLock { state in
      let candidates = state.armed.enumerated().filter {
        $0.element.deadline <= target && (state.firesCancelledTimers || !$0.element.cancelled)
      }
      let first = candidates.min {
        ($0.element.deadline, $0.element.sequence) < ($1.element.deadline, $1.element.sequence)
      }
      guard let first else {
        if !state.firesCancelledTimers { state.armed.removeAll { $0.cancelled && $0.deadline <= target } }
        return nil
      }
      return state.armed.remove(at: first.offset)
    }
  }
}

struct ManualTimerHandle: TimerHandle {
  let host: ManualTimerHost
  let sequence: Int

  func cancel() {
    host.cancel(sequence)
  }
}
