import SwiftUI

#if canImport(UIKit)
  import UIKit
#endif

/// The app's own colour, for what can be tapped or is chosen: one of five to choose (docs/spec.md, "Display"). What says
/// something by its colour (`Meaning`, the heart) keeps it whichever this is.
public enum Accent: String, CaseIterable, Sendable {
  /// The icon's.
  case violet
  case sea
  case forest
  case sunset
  case cherry

  /// For words and signs, on a page, on a cell and on the bubble of a message. On a light screen those of the last four are
  /// a little deeper than `fill`: a bubble is darker than a page.
  public var words: Shade {
    switch self {
    case .violet: Shade(light: 0x5048D6, dark: 0xA39DFF, strongLight: 0x3B34B0, strongDark: 0xC9C5FF)
    case .sea: Shade(light: 0x0A6DA5, dark: 0x5FBCFE, strongLight: 0x04456A, strongDark: 0xA2D8FF)
    case .forest: Shade(light: 0x1D7648, dark: 0x65CB8F, strongLight: 0x0F4B2C, strongDark: 0xA7E1BB)
    // On a dark screen nearer to orange: red words say there that something failed.
    case .sunset: Shade(light: 0xB73D0B, dark: 0xFFA07A, strongLight: 0x762404, strongDark: 0xFFCBB5)
    case .cherry: Shade(light: 0xB43671, dark: 0xFF82B7, strongLight: 0x742048, strongDark: 0xFFB9D3)
    }
  }

  /// Under the white words of a main button. Black ones can be read on a dark screen's too: iOS writes those of a button in
  /// its bars in black there.
  public var fill: Shade {
    switch self {
    case .violet: Shade(light: 0x5048D6, dark: 0x6A63EE, strongLight: 0x3B34B0, strongDark: 0x5048D6)
    case .sea: Shade(light: 0x0A6FA8, dark: 0x227CB6, strongLight: 0x04456A, strongDark: 0x0A6FA8)
    case .forest: Shade(light: 0x1E7A4B, dark: 0x2D8556, strongLight: 0x0F4B2C, strongDark: 0x1E7A4B)
    case .sunset: Shade(light: 0xC2410C, dark: 0xCD4B1C, strongLight: 0x762404, strongDark: 0xC2410C)
    case .cherry: Shade(light: 0xBE3A78, dark: 0xC94481, strongLight: 0x742048, strongDark: 0xBE3A78)
    }
  }
}

extension EnvironmentValues {
  /// The accent chosen. A view that draws needs no more than `.tint`, `.appAccent` and `.accentFill`, which follow it.
  public var accent: Accent {
    get { self[AccentKey.self] }
    set { self[AccentKey.self] = newValue }
  }
}

#if canImport(UIKit)
  /// Carries the accent from the app's window to every view in it, UIKit's and SwiftUI's, the cells of the lists and the
  /// sheets too (decision 0015): the colours below ask it when they are drawn, so nothing is built anew for another one.
  public struct AccentTrait: UITraitDefinition {
    public static let defaultValue = Accent.violet
    public static let affectsColorAppearance = true
    public static let name = "Accent"
  }

  extension UITraitCollection {
    public var accent: Accent { self[AccentTrait.self] }
  }

  extension UIMutableTraits {
    public var accent: Accent {
      get { self[AccentTrait.self] }
      set { self[AccentTrait.self] = newValue }
    }
  }

  private struct AccentKey: UITraitBridgedEnvironmentKey {
    static let defaultValue = Accent.violet

    static func read(from traits: UITraitCollection) -> Accent { traits.accent }
    static func write(to traits: inout any UIMutableTraits, value: Accent) { traits.accent = value }
  }

  extension UIColor {
    /// For words and signs: also the tint of the app's window, and with it SwiftUI's `.tint`.
    public static let appAccent = UIColor { $0.accent.words.uiColor(for: $0) }
    static let accentFill = UIColor { $0.accent.fill.uiColor(for: $0) }
  }
#else
  private struct AccentKey: EnvironmentKey {
    static let defaultValue = Accent.violet
  }
#endif
