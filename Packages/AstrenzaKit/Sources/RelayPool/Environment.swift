import Foundation
import HTTPFetch
import Network
import NostrKit
import RelayCore
import Synchronization

/// Reads NIP-11 documents with `Accept: application/nostr+json` through `PublicHTTPSLoader`, like every other load
/// from a name the network gave (decision 0002, "Host rule for loads"): HTTPS only, the name and every address it
/// resolves to public, every redirect refused, no cookies or cache, the app's `User-Agent`, a size cap while the body
/// streams, one deadline. A relay list could otherwise point the app at a relay whose document redirects into the
/// local network.
public struct URLSessionInformationFetcher: RelayInformationFetcher {
  public enum FetchError: Error, Hashable, Sendable {
    /// Not a `wss` relay: a `ws` relay's document would be plain HTTP, which the loader refuses.
    case notARelayURL
  }

  /// Documents larger than this are refused (they are a few kilobytes).
  public static let maximumSize = 256 * 1024

  private let loader: PublicHTTPSLoader
  private let meter: DataUseMeter?

  public init(
    userAgent: String, timeout: TimeInterval = PublicHTTPSLoader.defaultTimeout, meter: DataUseMeter? = nil
  ) {
    self.init(loader: PublicHTTPSLoader(userAgent: userAgent, timeout: timeout), meter: meter)
  }

  /// Tests pass a loader on a stub URL protocol and resolver.
  package init(loader: PublicHTTPSLoader, meter: DataUseMeter? = nil) {
    self.loader = loader
    self.meter = meter
  }

  /// The HTTPS URL of a `wss` relay's document; nil for a `ws` relay, whose document is not fetched (NIP-11 is a hint,
  /// and App Transport Security refuses plain HTTP anyway).
  public static func documentURL(_ relay: RelayURL) -> URL? {
    guard var components = URLComponents(string: relay.string), components.scheme == "wss" else { return nil }
    components.scheme = "https"
    return components.url
  }

  /// The document, or `FetchError.notARelayURL`, an `HTTPSLoadError`, or the decoding error of a document that is not
  /// NIP-11 JSON.
  public func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument {
    guard let url = Self.documentURL(relay) else { throw FetchError.notARelayURL }
    let resource = try await loader.load(url, accept: "application/nostr+json", maximumSize: Self.maximumSize)
    // With the relay's messages, and by its text as they are.
    meter?.count(.relay(relay)) { $0.down += Int64(resource.body.count) }
    return try RelayInformationDocument(json: [UInt8](resource.body))
  }
}

/// The network path as the pool sees it.
public struct NetworkPathStatus: Hashable, Sendable {
  public var available: Bool
  /// Interface types in use (for example "wifi", "cellular"); a change while available means sockets may be dead.
  public var interfaces: [String]
  /// Mobile data, as the page "Data use" tells it from everything else.
  public var isMobileData: Bool { interfaces.contains("cellular") && !interfaces.contains("wifi") }
  /// Low Data Mode, and an expensive path (cellular, a hotspot): inputs for mobile data mode (R7, M2c).
  public var isConstrained: Bool
  public var isExpensive: Bool

  public init(available: Bool, interfaces: [String] = [], isConstrained: Bool = false, isExpensive: Bool = false) {
    self.available = available
    self.interfaces = interfaces
    self.isConstrained = isConstrained
    self.isExpensive = isExpensive
  }
}

/// Network path updates.
public protocol NetworkPathSource: Sendable {
  func statuses() -> AsyncStream<NetworkPathStatus>
}

/// `NWPathMonitor` behind `NetworkPathSource`.
public struct SystemNetworkPathSource: NetworkPathSource {
  public init() {}

  public func statuses() -> AsyncStream<NetworkPathStatus> {
    AsyncStream { continuation in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in
        continuation.yield(Self.status(path))
      }
      continuation.onTermination = { _ in monitor.cancel() }
      monitor.start(queue: DispatchQueue(label: "astrenza.relaypool.path"))
    }
  }

  static func status(_ path: NWPath) -> NetworkPathStatus {
    let types: [(NWInterface.InterfaceType, String)] = [
      (.wifi, "wifi"), (.cellular, "cellular"), (.wiredEthernet, "wired"), (.loopback, "loopback"), (.other, "other"),
    ]
    return NetworkPathStatus(
      available: path.status == .satisfied,
      interfaces: types.filter { path.usesInterfaceType($0.0) }.map(\.1),
      isConstrained: path.isConstrained, isExpensive: path.isExpensive)
  }
}

/// A foreground (true) or background (false) change and its number in its subscription (1, 2, 3, ...).
public struct LifecycleChange: Hashable, Sendable {
  public let number: Int
  public let isForeground: Bool

  public init(number: Int, isForeground: Bool) {
    self.number = number
    self.isForeground = isForeground
  }
}

/// The app's state and the number of the last change of the subscription that it already reflects (0: none).
public struct LifecycleSnapshot: Hashable, Sendable {
  public let isForeground: Bool
  public let after: Int

  public init(isForeground: Bool, after: Int) {
    self.isForeground = isForeground
    self.after = after
  }
}

/// A subscription to the app's lifecycle: the changes from the moment it was made, in posting order and numbered,
/// and a snapshot of the current state that says which of those changes it already reflects.
public struct LifecycleSubscription: Sendable {
  public let changes: AsyncStream<LifecycleChange>
  public let snapshot: @Sendable () async -> LifecycleSnapshot

  public init(changes: AsyncStream<LifecycleChange>, snapshot: @escaping @Sendable () async -> LifecycleSnapshot) {
    self.changes = changes
    self.snapshot = snapshot
  }
}

/// Foreground and background changes of the app.
public protocol ApplicationLifecycleSource: Sendable {
  /// Subscribes from the moment this returns; nothing posted later is lost (the stream buffers it).
  func subscribe() -> LifecycleSubscription
}

/// Foreground and background changes from two notifications, in the order they were posted (M2b-3 review R4): both
/// observers run on the main queue and yield synchronously into one stream, so a background followed by a foreground
/// is never reordered, and nothing posted after `subscribe()` returns is lost. The observers number the changes and
/// are removed when the stream ends. The snapshot reads `isForeground` and the number of the last change in one turn
/// of the main actor, where the observers also run, so no change can fall between the two reads.
public struct NotificationLifecycleSource: ApplicationLifecycleSource {
  let center: NotificationCenter
  let background: Notification.Name
  let foreground: Notification.Name
  let currentState: @MainActor @Sendable () -> Bool

  public init(
    center: NotificationCenter = .default, background: Notification.Name, foreground: Notification.Name,
    isForeground: @escaping @MainActor @Sendable () -> Bool
  ) {
    self.center = center
    self.background = background
    self.foreground = foreground
    currentState = isForeground
  }

  public func subscribe() -> LifecycleSubscription {
    let counter = Counter()
    let changes = AsyncStream<LifecycleChange> { continuation in
      let yield: @Sendable (Bool) -> Void = { value in
        continuation.yield(LifecycleChange(number: counter.next(), isForeground: value))
      }
      let observers = Observers(
        center: center,
        tokens: [
          center.addObserver(forName: background, object: nil, queue: .main) { _ in yield(false) },
          center.addObserver(forName: foreground, object: nil, queue: .main) { _ in yield(true) },
        ])
      continuation.onTermination = { _ in observers.remove() }
    }
    let currentState = currentState
    return LifecycleSubscription(changes: changes) {
      await MainActor.run { LifecycleSnapshot(isForeground: currentState(), after: counter.last) }
    }
  }

  /// The number of the last change.
  private final class Counter: Sendable {
    private let value = Mutex(0)

    var last: Int { value.withLock { $0 } }

    func next() -> Int {
      value.withLock { value in
        value += 1
        return value
      }
    }
  }

  /// The observer tokens, removed once when the stream ends.
  private final class Observers: @unchecked Sendable {
    let center: NotificationCenter
    let tokens: [any NSObjectProtocol]

    init(center: NotificationCenter, tokens: [any NSObjectProtocol]) {
      self.center = center
      self.tokens = tokens
    }

    func remove() {
      for token in tokens { center.removeObserver(token) }
    }
  }
}

#if canImport(UIKit)
  import UIKit

  /// `UIApplication` background and foreground notifications, in posting order, and its `applicationState`.
  public struct SystemApplicationLifecycleSource: ApplicationLifecycleSource {
    public init() {}

    public func subscribe() -> LifecycleSubscription {
      NotificationLifecycleSource(
        background: UIApplication.didEnterBackgroundNotification,
        foreground: UIApplication.willEnterForegroundNotification, isForeground: Self.applicationIsForeground
      ).subscribe()
    }

    @MainActor static func applicationIsForeground() -> Bool {
      UIApplication.shared.applicationState != .background
    }
  }
#endif

extension RelayPool {
  /// Follows a network path source until the returned task is cancelled. The stream is taken before this returns.
  public func follow(paths source: some NetworkPathSource) -> Task<Void, Never> {
    let statuses = source.statuses()
    return Task { [weak self] in
      for await status in statuses { await self?.setNetworkPath(status) }
    }
  }

  /// Follows the app's lifecycle until the returned task is cancelled (the M2b-3 re-review's F3, gate G5). It
  /// subscribes first, then takes the snapshot and sets the pool to it, then applies only the changes numbered after
  /// the snapshot: changes buffered before the snapshot was read are already in it and are dropped, so a stale
  /// transition never runs after the current state (no socket opened for a foreground that is already over).
  public func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never> {
    let subscription = source.subscribe()
    let snapshot = await subscription.snapshot()
    setForeground(snapshot.isForeground)
    return Task { [weak self] in
      for await change in subscription.changes where change.number > snapshot.after {
        await self?.setForeground(change.isForeground)
      }
    }
  }
}
