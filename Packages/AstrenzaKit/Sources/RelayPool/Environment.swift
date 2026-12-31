import Foundation
import HTTPFetch
import Network
import NostrKit
import RelayCore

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

/// Where the app is, for its connections.
public enum AppPlace: Hashable, Sendable {
  case front
  /// It was left a moment ago (`LingeringLifecycle`): the connections stay, and nothing new is asked over them.
  case leaving
  case away

  public init(isForeground: Bool) { self = isForeground ? .front : .away }

  public var keepsConnections: Bool { self != .away }
}

/// Where the app went, and the change's number: each one's is higher than that of the one before.
public struct LifecycleChange: Hashable, Sendable {
  public let number: Int
  public let place: AppPlace

  public init(number: Int, place: AppPlace) {
    self.number = number
    self.place = place
  }

  public init(number: Int, isForeground: Bool) {
    self.init(number: number, place: AppPlace(isForeground: isForeground))
  }
}

/// The app's state and the number of the last change of the subscription that it already reflects (0: none).
public struct LifecycleSnapshot: Hashable, Sendable {
  public let place: AppPlace
  public let after: Int

  public init(place: AppPlace, after: Int) {
    self.place = place
    self.after = after
  }

  public init(isForeground: Bool, after: Int) { self.init(place: AppPlace(isForeground: isForeground), after: after) }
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

extension ApplicationLifecycleSource {
  /// Returns once the app is not leaving any more: its connections close now, or it is in front again.
  public func hasLeft() async {
    let subscription = subscribe()
    let snapshot = await subscription.snapshot()
    guard snapshot.place == .leaving else { return }
    for await change in subscription.changes where change.number > snapshot.after && change.place != .leaving { return }
  }
}

extension RelayPool {
  /// Follows the app's lifecycle until the returned task is cancelled (the M2b-3 re-review's F3, gate G5). It
  /// subscribes first, then takes the snapshot and sets the pool to it, then applies only the changes numbered after
  /// the snapshot: changes buffered before the snapshot was read are already in it and are dropped, so a stale
  /// transition never runs after the current state (no socket opened for a foreground that is already over).
  public func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never> {
    let subscription = source.subscribe()
    let snapshot = await subscription.snapshot()
    setForeground(snapshot.place.keepsConnections)
    return Task { [weak self] in
      for await change in subscription.changes where change.number > snapshot.after {
        await self?.setForeground(change.place.keepsConnections)
      }
    }
  }
}
