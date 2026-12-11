import Testing

@testable import SyncCore

/// The address rule for names from the network: synthetic addresses from the documentation ranges stand for public
/// ones (R12).
struct PublicAddressTests {
  static func v4(_ text: String) throws -> HostAddress {
    let parts = text.split(separator: ".").compactMap { UInt8($0) }
    return try #require(HostAddress(v4: parts))
  }

  /// `text` in full form, eight groups of four hex digits joined by `:`.
  static func v6(_ text: String) throws -> HostAddress {
    let groups = text.split(separator: ":").compactMap { UInt16($0, radix: 16) }
    try #require(groups.count == 8)
    return try #require(HostAddress(v6: groups.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }))
  }

  @Test(arguments: [
    "0.0.0.0", "0.1.2.3", "10.0.0.1", "10.255.255.255", "100.64.0.1", "100.127.255.254", "127.0.0.1", "127.8.8.8",
    "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.168.0.1", "224.0.0.251", "239.255.255.250", "240.0.0.1",
    "255.255.255.255",
  ])
  func aLocalOrUnusableIPv4AddressIsRefused(text: String) throws {
    #expect(try !Self.v4(text).isPublic)
  }

  @Test(arguments: [
    "1.1.1.1", "9.255.255.255", "11.0.0.1", "100.63.255.255", "100.128.0.1", "126.255.255.255", "128.0.0.1",
    "169.253.0.1", "172.15.255.255", "172.32.0.1", "192.167.0.1", "192.169.0.1", "192.0.2.10", "198.18.0.1",
    "203.0.113.10", "223.255.255.255",
  ])
  func aPublicIPv4AddressIsAllowed(text: String) throws {
    #expect(try Self.v4(text).isPublic)
  }

  @Test(arguments: [
    "0000:0000:0000:0000:0000:0000:0000:0000", "0000:0000:0000:0000:0000:0000:0000:0001",
    "fe80:0000:0000:0000:0000:0000:0000:0001", "febf:ffff:0000:0000:0000:0000:0000:0001",
    "fec0:0000:0000:0000:0000:0000:0000:0001", "fc00:0000:0000:0000:0000:0000:0000:0001",
    "fd12:3456:789a:0000:0000:0000:0000:0001", "ff02:0000:0000:0000:0000:0000:0000:00fb",
    "0064:ff9b:0001:0000:0000:0000:0a00:0001",
    // IPv4-mapped, IPv4-translated, IPv4-compatible, NAT64 and 6to4 forms of local IPv4 addresses.
    "0000:0000:0000:0000:0000:ffff:7f00:0001", "0000:0000:0000:0000:0000:ffff:c0a8:0101",
    "0000:0000:0000:0000:0000:ffff:a9fe:a9fe", "0000:0000:0000:0000:0000:ffff:6440:0001",
    "0000:0000:0000:0000:0000:0000:0a00:0001", "0064:ff9b:0000:0000:0000:0000:7f00:0001",
    "0064:ff9b:0000:0000:0000:0000:ac10:0001", "2002:c0a8:0101:0000:0000:0000:0000:0001",
    "2002:7f00:0001:0000:0000:0000:0000:0001", "0000:0000:0000:0000:ffff:0000:7f00:0001",
    "0000:0000:0000:0000:ffff:0000:c0a8:0101",
  ])
  func aLocalIPv6AddressOrAnEmbeddedLocalIPv4AddressIsRefused(text: String) throws {
    #expect(try !Self.v6(text).isPublic)
  }

  @Test(arguments: [
    "2001:0db8:0000:0000:0000:0000:0000:0001", "2606:4700:0000:0000:0000:0000:0000:1111",
    "fe00:0000:0000:0000:0000:0000:0000:0001", "0000:0000:0000:0000:0000:ffff:cb00:710a",
    "0064:ff9b:0000:0000:0000:0000:cb00:710a", "2002:cb00:710a:0000:0000:0000:0000:0001",
    "0000:0000:0000:0000:ffff:0000:cb00:710a",
  ])
  func aPublicIPv6AddressOrAnEmbeddedPublicIPv4AddressIsAllowed(text: String) throws {
    #expect(try Self.v6(text).isPublic)
  }

  @Test func onlyFourOrSixteenBytesMakeAnAddress() {
    #expect(HostAddress(v4: [1, 2, 3]) == nil && HostAddress(v4: [1, 2, 3, 4, 5]) == nil)
    #expect(HostAddress(v6: [UInt8](repeating: 0, count: 15)) == nil)
    #expect(!HostAddress.v4([1, 2, 3]).isPublic && !HostAddress.v6([1]).isPublic)
  }

  @Test func aNameIsPublicOnlyWhenEveryAddressItResolvesToIs() async throws {
    let resolver = AddressTable(answers: [
      "public.example.com": [try Self.v4("203.0.113.10"), try Self.v6("2001:0db8:0000:0000:0000:0000:0000:0001")],
      "rebound.example.com": [try Self.v4("203.0.113.10"), try Self.v4("192.168.1.20")],
      "mapped.example.com": [try Self.v6("0000:0000:0000:0000:0000:ffff:7f00:0001")],
      "empty.example.com": [],
    ])
    #expect(await RouteDiscovery.verdict(forHost: "public.example.com", resolver: resolver) == .publicHost)
    #expect(
      await RouteDiscovery.verdict(forHost: "rebound.example.com", resolver: resolver) == .resolvesToALocalAddress)
    #expect(await RouteDiscovery.verdict(forHost: "mapped.example.com", resolver: resolver) == .resolvesToALocalAddress)
    #expect(await RouteDiscovery.verdict(forHost: "empty.example.com", resolver: resolver) == .unresolved)
    #expect(await RouteDiscovery.verdict(forHost: "missing.example.com", resolver: resolver) == .unresolved)
  }

  @Test func aNameThatIsNotPublicAsWrittenIsNeverResolved() async {
    struct Refuse: HostResolving {
      func addresses(of host: String) async throws -> [HostAddress] {
        Issue.record("\(host) was resolved")
        return []
      }
    }
    for host in ["localhost", "printer.local", "10.0.0.1", "router", "db.internal", "0x7f.1"] {
      #expect(await RouteDiscovery.verdict(forHost: host, resolver: Refuse()) == .notAPublicName)
    }
  }
}

/// Answers host names from a table; a name not in it does not resolve.
private struct AddressTable: HostResolving {
  struct NotFound: Error {}
  let answers: [String: [HostAddress]]

  func addresses(of host: String) async throws -> [HostAddress] {
    guard let addresses = answers[host] else { throw NotFound() }
    return addresses
  }
}
