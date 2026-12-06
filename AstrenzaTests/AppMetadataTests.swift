import Testing

@testable import Astrenza

struct AppMetadataTests {
  @Test func displayNameIsAstrenza() {
    #expect(AppMetadata.displayName == "Astrenza")
  }

  @Test func coreVersionComesFromAstrenzaCore() {
    #expect(AppMetadata.coreVersion.split(separator: ".").count == 3)
  }
}
