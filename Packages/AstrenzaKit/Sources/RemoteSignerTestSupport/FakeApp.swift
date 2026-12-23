import RelayPool
import RemoteSigner
import Synchronization

#if DEBUG
  /// The app's place on the screen, and the time the system gives it behind another app.
  public final class FakeApp: ApplicationLifecycleSource, BackgroundTime, Sendable {
    private struct State: Sendable {
      var number = 0
      var isForeground = true
      var followers: [AsyncStream<LifecycleChange>.Continuation] = []
      var expired: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    public func subscribe() -> LifecycleSubscription {
      let (changes, continuation) = AsyncStream<LifecycleChange>.makeStream()
      state.withLock { $0.followers.append(continuation) }
      return LifecycleSubscription(changes: changes) {
        self.state.withLock { LifecycleSnapshot(isForeground: $0.isForeground, after: $0.number) }
      }
    }

    public func setForeground(_ value: Bool) {
      state.withLock { state in
        state.number += 1
        state.isForeground = value
        for follower in state.followers {
          follower.yield(LifecycleChange(number: state.number, isForeground: value))
        }
      }
    }

    public func begin(expired: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
      state.withLock { $0.expired = expired }
      return { self.state.withLock { $0.expired = nil } }
    }

    public var hasBackgroundTime: Bool { state.withLock { $0.expired != nil } }

    public func expire() {
      state.withLock { $0.expired }?()
    }
  }
#endif
