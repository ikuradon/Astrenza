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
    self.init(userAgent: userAgent, timeout: timeout, protocolClasses: nil)
  }

  /// `protocolClasses` serve test responses.
  init(userAgent: String, timeout: TimeInterval, protocolClasses: [AnyClass]?) {
    self.userAgent = userAgent
    let configuration = URLSessionConfiguration.ephemeral
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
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
    // Streamed, and stopped at the cap: a relay cannot make the app buffer a large or endless body (M2b-3 review m2).
    let (bytes, response) = try await session.bytes(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
      bytes.task.cancel()
      throw FetchError.status(status)
    }
    guard response.expectedContentLength <= Int64(Self.maximumSize) else {
      bytes.task.cancel()
      throw FetchError.tooLarge
    }
    var body: [UInt8] = []
    for try await byte in bytes {
      guard body.count < Self.maximumSize else {
        bytes.task.cancel()
        throw FetchError.tooLarge
      }
      body.append(byte)
    }
    return try RelayInformationDocument(json: body)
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

/// Foreground and background changes from two notifications, in the order they were posted (M2b-3 review R4): both
/// observers run on the main queue and yield synchronously into one stream, so a background followed by a foreground
/// is never reordered, and nothing posted after `foregroundChanges()` returns is lost (the stream buffers it). The
/// observers are removed when the stream ends.
public struct NotificationLifecycleSource: ApplicationLifecycleSource {
  let center: NotificationCenter
  let background: Notification.Name
  let foreground: Notification.Name

  public init(center: NotificationCenter = .default, background: Notification.Name, foreground: Notification.Name) {
    self.center = center
    self.background = background
    self.foreground = foreground
  }

  public func foregroundChanges() -> AsyncStream<Bool> {
    AsyncStream { continuation in
      let observers = Observers(
        center: center,
        tokens: [
          center.addObserver(forName: background, object: nil, queue: .main) { _ in continuation.yield(false) },
          center.addObserver(forName: foreground, object: nil, queue: .main) { _ in continuation.yield(true) },
        ])
      continuation.onTermination = { _ in observers.remove() }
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

  /// `UIApplication` background and foreground notifications, in posting order.
  public struct SystemApplicationLifecycleSource: ApplicationLifecycleSource {
    public init() {}

    public func foregroundChanges() -> AsyncStream<Bool> {
      NotificationLifecycleSource(
        background: UIApplication.didEnterBackgroundNotification,
        foreground: UIApplication.willEnterForegroundNotification
      ).foregroundChanges()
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
