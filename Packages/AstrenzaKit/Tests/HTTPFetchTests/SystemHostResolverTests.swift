import SyncCore
import Testing

@testable import HTTPFetch

/// The system resolver on a name the device answers itself (no network).
struct SystemHostResolverTests {
  @Test func localhostResolvesToLoopbackAddressesThatAreNotPublic() async throws {
    let addresses = try await SystemHostResolver().addresses(of: "localhost")
    #expect(!addresses.isEmpty)
    #expect(addresses.allSatisfy { !$0.isPublic }, "\(addresses)")
    #expect(addresses.contains(.v4([127, 0, 0, 1])) || addresses.contains(.v6([UInt8](repeating: 0, count: 15) + [1])))
  }
}
