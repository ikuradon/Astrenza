import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import RemoteSignerTestSupport
import SignerCore
import Synchronization
import Testing

@testable import RemoteSigner

extension Trait where Self == TimeLimitTrait {
  /// Stops a test that hangs; it never decides a result that ends. Generous, because the limit counts from the start
  /// of the run, waiting for a thread included, so a tighter cap fails on runner speed.
  static var hangCap: Self { .timeLimit(.minutes(20)) }
}

let one = RelayURL("wss://relay.example.com/one")
let two = RelayURL("wss://relay.example.com/two")
let own = TestSigner(label: "signer-own")
let account = TestSigner(label: "signer-account")
let stranger = TestSigner(label: "signer-stranger")

/// A remote signer behind fake relays, on manual clocks: time moves only when a test says so.
struct SignerTestBed {
  let network: SignerNetwork
  let clock = ManualMonotonicClock()
  let host: ManualTimerHost
  let app = FakeApp()
  let environment: SignerEnvironment

  init(_ relays: [FakeRelayConfig] = [FakeRelayConfig(url: one)], secret: String? = nil) {
    network = SignerNetwork(signer: FakeSigner(own: own, account: account, secret: secret), relays: relays)
    host = ManualTimerHost(clock: clock)
    environment = SignerEnvironment(
      transport: network, informationFetcher: FakeInformationFetcher(), timerHost: host, monotonicClock: clock,
      wallClock: ManualWallClock(following: clock), lifecycle: app, backgroundTime: app)
  }

  /// The signer over a connection that was made before.
  func signer(on relays: [RelayURL] = [one], limits: SignerLimits = SignerLimits()) -> RemoteSigner {
    var environment = environment
    environment.limits = limits
    let connection = SignerConnection(clientKey: client.accountKey, signer: own.publicKey, relays: relays)
    return RemoteSigner(account: account.publicKey, connection: connection, environment: environment)
  }

  /// Lets the reconnect waits pass, a second at a time, until `condition` holds.
  func advance(until condition: () -> Bool) async {
    while !condition(), !Task.isCancelled {
      await host.advance(by: .seconds(1))
      for _ in 0..<50 { await Task.yield() }
    }
  }
}

let client = TestSigner(label: "signer-client")

/// Waits without a deadline: a test that hangs is stopped by its cap.
func eventually(_ condition: () async -> Bool) async {
  while !(await condition()), !Task.isCancelled { await Task.yield() }
}

/// The app's place on the screen, and the time the system gives it behind another app.
final class FakeApp: ApplicationLifecycleSource, BackgroundTime, Sendable {
  private struct State: Sendable {
    var number = 0
    var isForeground = true
    var followers: [AsyncStream<LifecycleChange>.Continuation] = []
    var expired: (@Sendable () -> Void)?
  }

  private let state = Mutex(State())

  func subscribe() -> LifecycleSubscription {
    let (changes, continuation) = AsyncStream<LifecycleChange>.makeStream()
    state.withLock { $0.followers.append(continuation) }
    return LifecycleSubscription(changes: changes) {
      self.state.withLock { LifecycleSnapshot(isForeground: $0.isForeground, after: $0.number) }
    }
  }

  func setForeground(_ value: Bool) {
    state.withLock { state in
      state.number += 1
      state.isForeground = value
      for follower in state.followers {
        follower.yield(LifecycleChange(number: state.number, isForeground: value))
      }
    }
  }

  func begin(expired: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
    state.withLock { $0.expired = expired }
    return { self.state.withLock { $0.expired = nil } }
  }

  var hasBackgroundTime: Bool { state.withLock { $0.expired != nil } }

  func expire() {
    state.withLock { $0.expired }?()
  }
}
