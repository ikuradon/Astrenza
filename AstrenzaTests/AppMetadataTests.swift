import Foundation
import Testing

@testable import Astrenza

struct AppMetadataTests {
  @Test func displayNameIsAstrenza() {
    #expect(AppMetadata.displayName == "Astrenza")
  }

  /// iOS lists the Debug app beside the one for every day, under a name of its own: whoever allowed the camera under the
  /// other name would change the other app.
  @Test func aRefusedCameraIsAllowedUnderTheNameIOSHasForThisApp() throws {
    let name = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
    #expect(WriteProblem.cameraDenied.message.hasSuffix("in the Settings app, under \(name)."))
  }

  /// A second window would keep its own copy of what the first one writes, the open payments among it.
  @Test func theAppHasOneWindow() throws {
    let manifest = try #require(
      Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
  }
}
