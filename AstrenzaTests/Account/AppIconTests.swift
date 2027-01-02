import AstrenzaDesign
import Foundation
import SwiftUI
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
    // The tests run in a Debug build, whose own icon is another one. The page shows that one.
    #expect(own["CFBundleIconName"] as? String == "AppIconDev")
    #expect(AppIcon.pixelPlanet.picture == "AppIcons/AppIconDev")
    for icon in AppIcon.allCases { #expect(UIImage(named: icon.picture)?.size == CGSize(width: 60, height: 60)) }
  }

  /// 4.5:1, what WCAG asks of text: every accent on every background the app writes on, and the words of a filled button.
  /// Those are white, but iOS writes a toolbar's in black on dark screens.
  @Test(arguments: Accent.allCases, [UIUserInterfaceStyle.light, .dark])
  func theAccentColourIsReadable(_ accent: Accent, _ style: UIUserInterfaceStyle) {
    let backgrounds: [UIColor] = [
      .systemBackground, .secondarySystemBackground, .tertiarySystemBackground, .systemGroupedBackground,
      .secondarySystemGroupedBackground,
    ]
    for level in [UIUserInterfaceLevel.base, .elevated] {
      let traits = UITraitCollection {
        $0.userInterfaceStyle = style
        $0.userInterfaceLevel = level
        $0.accent = accent
      }
      for background in backgrounds {
        #expect(Self.contrast(.appAccent, background, traits) >= 4.5, "\(background)")
      }
      let fill = UIColor(Color.accentFill)
      #expect(Self.contrast(.white, fill, traits) >= 4.5)
      if style == .dark { #expect(Self.contrast(.black, fill, traits) >= 4.5) }
      // What iOS draws with before the app has a window.
      if accent == .violet {
        #expect(Self.contrast(.accent, .appAccent, traits) == 1)
      }
    }
  }

  private static func contrast(_ one: UIColor, _ other: UIColor, _ traits: UITraitCollection) -> Double {
    let lights = [one, other].map { luminance($0.resolvedColor(with: traits)) }.sorted()
    return (lights[1] + 0.05) / (lights[0] + 0.05)
  }

  private static func luminance(_ color: UIColor) -> Double {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    color.getRed(&red, green: &green, blue: &blue, alpha: nil)
    let linear = [red, green, blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}
