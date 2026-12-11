import AstrenzaCore
import Synchronization

/// A wake-up the host armed; cancelling is best effort (a sleeper may already be running its callback), which is why
/// the driver checks a token on every wake-up.
public protocol TimerHandle: Sendable {
  func cancel()
}

/// Runs a callback at or after a monotonic deadline. Production sleeps (`TaskTimerHost`); tests fire by hand.
public protocol TimerHost: Sendable {
  func arm(at deadline: Instant, _ fire: @escaping @Sendable () async -> Void) -> any TimerHandle
}

/// Sleeps in a task per armed timer, on the system's continuous clock.
public struct TaskTimerHost: TimerHost {
  private let clock: any MonotonicClock

  public init(clock: any MonotonicClock) {
    self.clock = clock
  }

  public func arm(at deadline: Instant, _ fire: @escaping @Sendable () async -> Void) -> any TimerHandle {
    let clock = clock
    let task = Task {
      let delay = deadline - clock.now
      if delay > .zero {
        do {
          try await Task.sleep(for: .milliseconds(delay.milliseconds))
        } catch {
          return  // Cancelled.
        }
      }
      guard !Task.isCancelled else { return }
      await fire()
    }
    return TaskTimerHandle(task: task)
  }
}

struct TaskTimerHandle: TimerHandle {
  let task: Task<Void, Never>

  func cancel() {
    task.cancel()
  }
}

/// The `TimerDriver` of the shells (decision 0002, R3): it schedules the timers state machines ask for on a host and
/// drops a wake-up whose timer was moved or cancelled meanwhile (M2b-3 shell line), so a stale timer never reaches a
/// machine. Every wake-up goes to `wake(key, token)`; the owner then calls `fire(_:token:)`, which says whether the
/// wake-up is current.
public struct HostedTimerDriver<Key: Hashable & Sendable>: TimerDriver, Sendable {
  private var table = TimerTable<Key>()
  private var handles: [Key: any TimerHandle] = [:]
  private let host: any TimerHost
  private let clock: any MonotonicClock
  private let wake: @Sendable (Key, TimerToken) async -> Void

  /// Every wake-up goes to `wake`.
  public init(host: any TimerHost, clock: any MonotonicClock, wake: @escaping @Sendable (Key, TimerToken) async -> Void)
  {
    self.host = host
    self.clock = clock
    self.wake = wake
  }

  public var now: Instant { clock.now }

  public mutating func schedule(_ key: Key, at deadline: Instant) {
    let token = table.schedule(key, at: deadline)
    handles.removeValue(forKey: key)?.cancel()
    let wake = wake
    handles[key] = host.arm(at: deadline) { await wake(key, token) }
  }

  public mutating func cancel(_ key: Key) {
    table.cancel(key)
    handles.removeValue(forKey: key)?.cancel()
  }

  /// True when this wake-up is the pending timer of `key` (which is then no longer pending); false when the timer was
  /// moved or cancelled after the wake-up was armed.
  public mutating func fire(_ key: Key, token: TimerToken) -> Bool {
    guard table.fire(key, token: token) else { return false }
    handles[key] = nil
    return true
  }

  public var pendingKeys: Set<Key> { table.pendingKeys }

  public func deadline(of key: Key) -> Instant? {
    table.entry(of: key)?.deadline
  }
}

/// Forwards wake-ups to an owner that is created after its driver: an actor cannot capture itself while its stored
/// properties (the driver among them) are still being set, so the driver captures this and the owner connects later.
public final class WakeForwarder<Key: Hashable & Sendable>: Sendable {
  /// The closure sits in a struct, not bare in the mutex: a function value read through the mutex's `inout` comes back
  /// wrapped in more reabstraction thunks on every read, so each wake-up would lengthen the chain until releasing the
  /// forwarder overflowed the stack.
  private struct Target {
    let wake: @Sendable (Key, TimerToken) async -> Void
  }

  private let target = Mutex<Target?>(nil)

  public init() {}

  public func connect(_ wake: @escaping @Sendable (Key, TimerToken) async -> Void) {
    target.withLock { $0 = Target(wake: wake) }
  }

  public func wake(_ key: Key, _ token: TimerToken) async {
    let target = target.withLock { $0 }
    await target?.wake(key, token)
  }
}
