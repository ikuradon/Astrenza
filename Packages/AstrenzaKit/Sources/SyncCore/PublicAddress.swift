/// An address a host name resolved to: IPv4 (4 bytes) or IPv6 (16 bytes), in network order.
public enum HostAddress: Hashable, Sendable {
  case v4([UInt8])
  case v6([UInt8])

  /// Nil unless `bytes` holds exactly 4 bytes.
  public init?(v4 bytes: some Collection<UInt8>) {
    guard bytes.count == 4 else { return nil }
    self = .v4(Array(bytes))
  }

  /// Nil unless `bytes` holds exactly 16 bytes.
  public init?(v6 bytes: some Collection<UInt8>) {
    guard bytes.count == 16 else { return nil }
    self = .v6(Array(bytes))
  }

  /// Whether the app may connect to this address for a name from the network: not the device itself, its link, a
  /// private or shared network, a multicast group or an unusable range. Refused:
  /// - IPv4: 0.0.0.0/8 (unspecified; `0.0.0.0` reaches the device), 10/8, 172.16/12 and 192.168/16 (private),
  ///   100.64/10 (CGNAT, the carrier's shared network), 127/8 (loopback), 169.254/16 (link-local), 224/4 (multicast),
  ///   240/4 and the broadcast address (reserved).
  /// - IPv6: `::` and `::1`, fe80::/10 (link-local), fec0::/10 (the old site-local), fc00::/7 (unique local), ff00::/8
  ///   (multicast), 64:ff9b:1::/48 (NAT64 for local use); and the forms that carry an IPv4 address, judged by it:
  ///   ::ffff:0:0/96 (IPv4-mapped), ::ffff:0:0:0/96 (IPv4-translated, SIIT), ::/96 (IPv4-compatible), 64:ff9b::/96
  ///   (NAT64) and 2002::/16 (6to4).
  ///
  /// Documentation and benchmarking ranges (192.0.2/24, 198.18/15, 2001:db8::/32, ...) are not refused: they reach no
  /// local host, and proxies that answer every name with an address of their own (198.18/15 in "fake IP" setups) would
  /// otherwise stop every load.
  public var isPublic: Bool {
    switch self {
    case .v4(let bytes): Self.isPublicV4(bytes)
    case .v6(let bytes): Self.isPublicV6(bytes)
    }
  }

  private static func isPublicV4(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 4 else { return false }
    let (first, second) = (bytes[0], bytes[1])
    switch first {
    case 0, 10, 127: return false
    case 100 where (64...127).contains(second): return false
    case 169 where second == 254: return false
    case 172 where (16...31).contains(second): return false
    case 192 where second == 168: return false
    case 224...255: return false
    default: return true
    }
  }

  private static func isPublicV6(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 16 else { return false }
    let embedded = Array(bytes[12..<16])
    // ::/96 (IPv4-compatible; `::` and `::1` fall in it as 0.0.0.0 and 0.0.0.1) and ::ffff:0:0/96 (IPv4-mapped).
    if bytes[0..<10].allSatisfy({ $0 == 0 })
      && (bytes[10..<12].allSatisfy { $0 == 0 } || bytes[10..<12] == [0xFF, 0xFF])
    {
      return isPublicV4(embedded)
    }
    // ::ffff:0:0:0/96 (IPv4-translated): a stateless translator in the path delivers it to the IPv4 address.
    if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8..<12] == [0xFF, 0xFF, 0, 0] { return isPublicV4(embedded) }
    // 64:ff9b::/96, the well-known NAT64 prefix: the IPv4 address it translates to.
    if bytes[0..<12] == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublicV4(embedded) }
    // 64:ff9b:1::/48, NAT64 for local use.
    if bytes[0..<6] == [0x00, 0x64, 0xFF, 0x9B, 0x00, 0x01] { return false }
    // 2002::/16, 6to4: the IPv4 address in the next 32 bits.
    if bytes[0] == 0x20 && bytes[1] == 0x02 { return isPublicV4(Array(bytes[2..<6])) }
    switch bytes[0] {
    case 0xFF: return false  // multicast
    case 0xFC, 0xFD: return false  // unique local
    case 0xFE where bytes[1] & 0xC0 == 0x80 || bytes[1] & 0xC0 == 0xC0: return false  // link-local, site-local
    default: return true
    }
  }
}

/// Resolves a host name to its addresses. Production asks the system resolver; tests answer from a table.
public protocol HostResolving: Sendable {
  /// Every address the name resolves to. An error or no address means the name does not resolve.
  func addresses(of host: String) async throws -> [HostAddress]
}

/// What the public host rule says about a host name once it is resolved.
public enum PublicHostVerdict: Hashable, Sendable {
  case publicHost
  /// The name as written is not a public host name (`RouteDiscovery.isPublicHost`): it was not resolved.
  case notAPublicName
  /// The name resolves to at least one address that is not public.
  case resolvesToALocalAddress
  /// The name did not resolve, or resolved to no address.
  case unresolved
}

extension RouteDiscovery {
  /// The host rule for a load from an untrusted URL: a public host name as written, and every address it resolves to
  /// public (`HostAddress.isPublic`). One local address refuses the name, since the connection may pick any of them.
  ///
  /// Known limit: the name is resolved here and again when the connection is made, so a name whose answer changes in
  /// between (DNS rebinding) can still reach a local address. Connecting to the checked address instead would need a
  /// transport of our own for HTTPS (decision 0002, "Loads from untrusted URLs").
  public static func verdict(forHost host: String, resolver: some HostResolving) async -> PublicHostVerdict {
    guard isPublicHost(host) else { return .notAPublicName }
    guard let addresses = try? await resolver.addresses(of: host), !addresses.isEmpty else { return .unresolved }
    return addresses.allSatisfy(\.isPublic) ? .publicHost : .resolvesToALocalAddress
  }
}
