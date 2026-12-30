import Foundation
import Testing

@testable import Astrenza

struct AppMetadataTests {
  @Test func displayNameIsAstrenza() {
    #expect(AppMetadata.displayName == "Astrenza")
  }

  /// A second window would keep its own copy of what the first one writes, the open payments among it.
  @Test func theAppHasOneWindow() throws {
    let manifest = try #require(
      Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
  }
}
