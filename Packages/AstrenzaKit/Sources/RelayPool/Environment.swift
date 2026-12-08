import Foundation
import Network
import NostrKit
import RelayCore

/// Reads NIP-11 documents with `Accept: application/nostr+json` over an ephemeral session (no cookies), with the app's
/// `User-Agent` and a size cap.
public struct URLSessionInformationFetcher: RelayInformationFetcher {
  public enum FetchError: Error, Hashable, Sendable {
    case notARelayURL
    case status(Int)
    case tooLarge
  }

  /// Documents larger than this are refused (they are a few kilobytes).
  public static let maximumSize = 256 * 1024

  private let userAgent: String
  private let session: URLSession

  public init(userAgent: String, timeout: TimeInterval = 10) {
    self.userAgent = userAgent
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    session = URLSession(configuration: configuration)
  }

  /// The HTTP(S) URL of a relay's document: `wss` becomes `https`, `ws` becomes `http`.
  public static func documentURL(_ relay: RelayURL) -> URL? {
    guard var components = URLComponents(string: relay.string) else { return nil }
    switch components.scheme {
    case "wss": components.scheme = "https"
    case "ws": components.scheme = "http"
    default: return nil
    }
    return components.url
  }

  public func fetch(_ relay: RelayURL) async throws -> RelayInformationDocument {
    guard let url = Self.documentURL(relay) else { throw FetchError.notARelayURL }
    var request = URLRequest(url: url)
    request.setValue("application/nostr+json", forHTTPHeaderField: "Accept")
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw FetchError.status(status) }
    guard data.count <= Self.maximumSize else { throw FetchError.tooLarge }
    return try RelayInformationDocument(json: [UInt8](data))
  }
}

/// The network path as the pool sees it.
public struct NetworkPathStatus: Hashable, Sendable {
  public var available: Bool
  /// Interface types in use (for example "wifi", "cellular"); a change while available means sockets may be dead.
  public var interfaces: [String]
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

/// Foreground (true) and background (false) changes of the app.
public protocol ApplicationLifecycleSource: Sendable {
  func foregroundChanges() -> AsyncStream<Bool>
}

#if canImport(UIKit)
  import UIKit

  /// `UIApplication` background and foreground notifications.
  public struct SystemApplicationLifecycleSource: ApplicationLifecycleSource {
    public init() {}

    public func foregroundChanges() -> AsyncStream<Bool> {
      AsyncStream { continuation in
        let center = NotificationCenter.default
        let background = Task {
          for await _ in center.notifications(named: UIApplication.didEnterBackgroundNotification) {
            continuation.yield(false)
          }
        }
        let foreground = Task {
          for await _ in center.notifications(named: UIApplication.willEnterForegroundNotification) {
            continuation.yield(true)
          }
        }
        continuation.onTermination = { _ in
          background.cancel()
          foreground.cancel()
        }
      }
    }
  }
#endif

extension RelayPool {
  /// Follows a network path source until the returned task is cancelled.
  public func follow(paths source: some NetworkPathSource) -> Task<Void, Never> {
    Task { [weak self] in
      for await status in source.statuses() { await self?.setNetworkPath(status) }
    }
  }

  /// Follows the app's lifecycle until the returned task is cancelled.
  public func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> {
    Task { [weak self] in
      for await isForeground in source.foregroundChanges() { await self?.setForeground(isForeground) }
    }
  }
}
