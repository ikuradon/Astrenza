import Foundation
import Testing
import UIKit

@testable import Astrenza

@MainActor
struct AppIconTests {
  /// An icon that is offered and missing in the app's Info.plist cannot be chosen: iOS refuses the name.
  @Test func everyIconOfferedIsInTheApp() throws {
    let icons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
    let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
    #expect(Set(alternates.keys) == Set(AppIcon.allCases.compactMap(\.alternateName)))
    let own = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
    #expect(own["CFBundleIconName"] as? String == AppIcon.pixelPlanet.rawValue)
    for icon in AppIcon.allCases { #expect(UIImage(named: icon.picture)?.size == CGSize(width: 60, height: 60)) }
  }
}
