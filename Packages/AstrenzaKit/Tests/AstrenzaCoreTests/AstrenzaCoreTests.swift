import Testing

@testable import AstrenzaCore

struct AstrenzaCoreTests {
  @Test func versionIsSemantic() {
    let parts = AstrenzaCore.version.split(separator: ".")
    #expect(parts.count == 3)
    #expect(parts.allSatisfy { Int($0) != nil })
  }
}
