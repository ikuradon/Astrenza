import AstrenzaCore
import Foundation
import RelayCore
import RelayPool
import SignerCore

/// Everything the connection to a remote signer does I/O or reads time through.
public struct SignerEnvironment: Sendable {
  public var transport: any WebSocketTransport
  public var informationFetcher: any RelayInformationFetcher
  public var timerHost: any TimerHost
  public var monotonicClock: any MonotonicClock
  public var wallClock: any WallClock
  public var lifecycle: any ApplicationLifecycleSource
  /// Nil: the network is taken to be there.
  public var paths: (any NetworkPathSource)?
  public var backgroundTime: any BackgroundTime
  public var limits = SignerLimits()
  /// Counts what the relays send and are sent (docs/spec.md, "Data use").
  public var meter: DataUseMeter?
  /// How often the app connected to each relay lately. Somebody waits for a signature or a payment, so these
  /// connections are counted there and never held back.
  public var ledger: SharedConnectionLedger?

  public init(
    transport: any WebSocketTransport, informationFetcher: any RelayInformationFetcher, timerHost: any TimerHost,
    monotonicClock: any MonotonicClock, wallClock: any WallClock, lifecycle: any ApplicationLifecycleSource,
    paths: (any NetworkPathSource)? = nil, backgroundTime: any BackgroundTime = NoBackgroundTime()
  ) {
    self.transport = transport
    self.informationFetcher = informationFetcher
    self.timerHost = timerHost
    self.monotonicClock = monotonicClock
    self.wallClock = wallClock
    self.lifecycle = lifecycle
    self.paths = paths
    self.backgroundTime = backgroundTime
  }

  /// What the pool of a connection of one purpose runs with.
  package func pool(
    _ purpose: RelayPurposes, on relays: [RelayURL], output: any RelayPoolOutput
  ) -> RelayPoolEnvironment {
    var environment = RelayPoolEnvironment(
      transport: transport, informationFetcher: informationFetcher, timerHost: timerHost,
      monotonicClock: monotonicClock, wallClock: wallClock, output: output)
    environment.purpose = purpose
    // What a signer on this device says goes over no network.
    environment.meter = relays.contains(where: \.isOnThisDevice) ? nil : meter
    (environment.ledger, environment.connectionRule) = (ledger, .counted)
    return environment
  }

  #if os(iOS)
    /// The real network and clocks. `lifecycle`: the one the accounts' syncs follow.
    public static func live(
      lifecycle: any ApplicationLifecycleSource, userAgent: String = RelayPoolConfiguration(seed: 0).userAgent,
      meter: DataUseMeter? = nil, ledger: SharedConnectionLedger? = nil, pages: RelayPages? = nil
    ) -> SignerEnvironment {
      let clock = SystemMonotonicClock()
      var environment = SignerEnvironment(
        transport: URLSessionTransport(),
        informationFetcher: pages ?? URLSessionInformationFetcher(userAgent: userAgent, meter: meter),
        timerHost: TaskTimerHost(clock: clock), monotonicClock: clock, wallClock: SystemWallClock(),
        lifecycle: lifecycle, paths: SystemNetworkPathSource(),
        backgroundTime: SystemBackgroundTime())
      (environment.meter, environment.ledger) = (meter, ledger)
      return environment
    }
  #endif
}

/// Time to run on in the background. A signer on this phone is confirmed in its own app, with this one behind it, and
/// its answer reaches only who listens at that moment.
public protocol BackgroundTime: Sendable {
  /// Asks for time until the returned closure is called. `expired` is called when the system wants it back first.
  func begin(expired: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}

/// None: the connection closes as soon as the app leaves the front.
public struct NoBackgroundTime: BackgroundTime {
  public init() {}

  public func begin(expired: @escaping @Sendable () -> Void) -> @Sendable () -> Void { {} }
}

#if os(iOS)
  /// The time iOS gives an app that is still busy, some 30 seconds.
  public struct SystemBackgroundTime: BackgroundTime {
    public init() {}

    public func begin(expired: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
      let done = DispatchSemaphore(value: 0)
      // The time lasts as long as the block runs, on a queue of the system's own. When the time is up the system calls
      // the block once more, beside the one that waits.
      ProcessInfo.processInfo.performExpiringActivity(withReason: "Waiting for a signer or a wallet") { isExpired in
        if isExpired { expired() } else { done.wait() }
      }
      return { done.signal() }
    }
  }
#endif
