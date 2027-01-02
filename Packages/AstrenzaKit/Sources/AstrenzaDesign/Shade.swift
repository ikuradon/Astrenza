import SwiftUI

#if canImport(UIKit)
  import UIKit
#else
  import AppKit
#endif

/// One colour of the app's own: for a light and a dark screen, and for each with "Increase Contrast" on. Written as
/// 0xRRGGBB.
public struct Shade: Sendable, Equatable {
  public let light: UInt32
  public let dark: UInt32
  public let strongLight: UInt32
  public let strongDark: UInt32

  /// `strongLight` and `strongDark` are for "Increase Contrast".
  public init(light: UInt32, dark: UInt32, strongLight: UInt32, strongDark: UInt32) {
    (self.light, self.dark) = (light, dark)
    (self.strongLight, self.strongDark) = (strongLight, strongDark)
  }

  public func value(isDark: Bool, isStrong: Bool) -> UInt32 {
    isDark ? (isStrong ? strongDark : dark) : (isStrong ? strongLight : light)
  }

  #if canImport(UIKit)
    public var uiColor: UIColor { UIColor { uiColor(for: $0) } }

    func uiColor(for traits: UITraitCollection) -> UIColor {
      let value = value(isDark: traits.userInterfaceStyle == .dark, isStrong: traits.accessibilityContrast == .high)
      let parts = Self.parts(of: value)
      return UIColor(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }
  #endif

  public var color: Color {
    #if canImport(UIKit)
      Color(uiColor: uiColor)
    #else
      // For the tests, which run on a Mac.
      Color(
        nsColor: NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          let parts = Self.parts(of: value(isDark: isDark, isStrong: false))
          return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
        })
    #endif
  }

  static func parts(of value: UInt32) -> [CGFloat] {
    [16, 8, 0].map { CGFloat(value >> $0 & 0xFF) / 255 }
  }
}
