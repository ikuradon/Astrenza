import Darwin
import Dispatch
import SyncCore

/// Resolves host names with the system resolver (`getaddrinfo`), as a connection to the name would, on a background
/// queue because the call blocks.
public struct SystemHostResolver: HostResolving {
  struct Unresolved: Error {}

  public init() {}

  public func addresses(of host: String) async throws -> [HostAddress] {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try Self.lookUp(host) })
      }
    }
  }

  static func lookUp(_ host: String) throws -> [HostAddress] {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    // The system's default: IPv6 only where the device has it, IPv4 as mapped addresses where configured, and on an
    // IPv6-only network the synthesized NAT64 addresses a connection would use.
    hints.ai_flags = AI_DEFAULT
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, "443", &hints, &list) == 0, let first = list else { throw Unresolved() }
    defer { freeaddrinfo(first) }
    var addresses: [HostAddress] = []
    for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
      guard let socketAddress = entry.pointee.ai_addr else { continue }
      switch entry.pointee.ai_family {
      case AF_INET:
        let address = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        withUnsafeBytes(of: address) { addresses.append(HostAddress.v4($0.map { $0 })) }
      case AF_INET6:
        let address = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
        withUnsafeBytes(of: address) { addresses.append(HostAddress.v6($0.map { $0 })) }
      default:
        // An address family a connection cannot use here is not judged; a name with only such answers is unresolved.
        continue
      }
    }
    guard !addresses.isEmpty else { throw Unresolved() }
    return addresses
  }
}
