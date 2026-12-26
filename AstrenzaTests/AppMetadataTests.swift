import Foundation
import Testing

@testable import Astrenza

struct AppMetadataTests {
  @Test func displayNameIsAstrenza() {
    #expect(AppMetadata.displayName == "Astrenza")
  }

  @Test func coreVersionComesFromAstrenzaCore() {
    #expect(AppMetadata.coreVersion.split(separator: ".").count == 3)
  }

  /// A second window would keep its own copy of what the first one writes, the open payments among it.
  @Test func theAppHasOneWindow() throws {
    let manifest = try #require(
      Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
  }
}
