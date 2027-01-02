import SwiftUI

/// What a colour says. Each has one for words (4.5:1 at least on every ground of ours), one for signs beside words
/// (3:1), and one to stand under white words.
public enum Meaning: String, CaseIterable, Sendable {
  /// Money.
  case zap
  /// Something is not as it should be, and nothing is broken.
  case warning
  /// It is there, it arrived, it was sent.
  case done
  /// It failed, or what was entered is refused.
  case error

  public var text: Shade {
    switch self {
    case .zap, .warning: Shade(light: 0x9A4300, dark: 0xFF9F0A, strongLight: 0x7A3500, strongDark: 0xFFB84D)
    case .done: Shade(light: 0x1A6E2E, dark: 0x30D158, strongLight: 0x0F5220, strongDark: 0x6BE38A)
    case .error: Shade(light: 0xB80F1C, dark: 0xFF8A80, strongLight: 0x8F0A14, strongDark: 0xFFB0AA)
    }
  }

  public var sign: Shade {
    switch self {
    case .zap, .warning: Shade(light: 0xC25700, dark: 0xFF9F0A, strongLight: 0x7A3500, strongDark: 0xFFB84D)
    case .done: Shade(light: 0x248A3D, dark: 0x30D158, strongLight: 0x0F5220, strongDark: 0x6BE38A)
    case .error: Shade(light: 0xD70015, dark: 0xFF5A50, strongLight: 0x8F0A14, strongDark: 0xFFB0AA)
    }
  }

  public var fill: Shade {
    switch self {
    case .zap, .warning: Shade(light: 0xB34F00, dark: 0xB34F00, strongLight: 0x7A3500, strongDark: 0x7A3500)
    case .done: Shade(light: 0x1E7B34, dark: 0x1E7B34, strongLight: 0x0F5220, strongDark: 0x0F5220)
    case .error: Shade(light: 0xC5101E, dark: 0xC5101E, strongLight: 0x8F0A14, strongDark: 0x8F0A14)
    }
  }
}

extension Shade {
  /// What is said beside something more important. The system's own grey has 3.4:1 on white, too little for small
  /// letters.
  public static let textSecondary = Shade(
    light: 0x5C5C63, dark: 0xB4B4BA, strongLight: 0x3F3F45, strongDark: 0xD0D0D5)
  /// The heart of a reaction of one's own, and the number beside it.
  public static let likeSign = Shade(light: 0xE0244A, dark: 0xFF4D70, strongLight: 0xA30F34, strongDark: 0xFF9AAF)
  public static let likeText = Shade(light: 0xBA1440, dark: 0xFF8AA2, strongLight: 0x8F0F31, strongDark: 0xFFB3C2)
}

extension ShapeStyle where Self == Color {
  // Words.
  public static var textSecondary: Color { Colours.textSecondary }
  public static var zapText: Color { Colours.zap.text }
  public static var warningText: Color { Colours.warning.text }
  public static var doneText: Color { Colours.done.text }
  public static var errorText: Color { Colours.error.text }
  public static var likeText: Color { Colours.likeText }
  /// The accent chosen, where `.tint` cannot be written: in an attributed text, and for a colour itself.
  public static var appAccent: Color { Colours.appAccent }
  // Signs.
  public static var zapSign: Color { Colours.zap.sign }
  public static var warningSign: Color { Colours.warning.sign }
  public static var doneSign: Color { Colours.done.sign }
  public static var errorSign: Color { Colours.error.sign }
  public static var likeSign: Color { Colours.likeSign }
  // Under white words.
  public static var zapFill: Color { Colours.zap.fill }
  public static var warningFill: Color { Colours.warning.fill }
  public static var doneFill: Color { Colours.done.fill }
  public static var errorFill: Color { Colours.error.fill }
  /// The accent chosen, under a main button.
  public static var accentFill: Color { Colours.accentFill }

  // Lines and grounds, which carry no words of their own.

  /// Around a card, and between the posts of a conversation.
  public static var border: Color { Color.gray.opacity(0.3) }
  /// Where a picture is not there yet.
  public static var standIn: Color { Color.gray.opacity(0.2) }
  /// Under white words and signs on a picture: 5.7:1 on a white one.
  public static var overPicture: Color { Color.black.opacity(0.6) }
  /// Under what can be tapped or typed into, and the empty part of a bar.
  public static var control: Color { Colours.control }
  /// Under a part of a page that is set apart from it: a cover, a field in a list.
  public static var surface: Color { Colours.surface }
}

extension ShapeStyle where Self == AnyShapeStyle {
  /// What is the account's own, or chosen: the accent, pale.
  public static var ownMark: AnyShapeStyle { AnyShapeStyle(.tint.opacity(Colours.ownMark)) }
}

/// Made once: a colour that knows light and dark is asked for in every row.
public enum Colours {
  /// The share of the accent in `ownMark`.
  static let ownMark = 0.15

  struct Three: Sendable {
    let text, sign, fill: Color

    init(_ meaning: Meaning) { (text, sign, fill) = (meaning.text.color, meaning.sign.color, meaning.fill.color) }
  }

  static let zap = Three(.zap)
  static let warning = Three(.warning)
  static let done = Three(.done)
  static let error = Three(.error)
  static let textSecondary = Shade.textSecondary.color
  static let likeSign = Shade.likeSign.color
  static let likeText = Shade.likeText.color

  #if canImport(UIKit)
    static let appAccent = Color(uiColor: .appAccent)
    static let accentFill = Color(uiColor: .accentFill)
    static let control = Color(uiColor: .tertiarySystemFill)
    static let surface = Color(uiColor: .secondarySystemBackground)
  #else
    static let appAccent = Accent.violet.words.color
    static let accentFill = Accent.violet.fill.color
    static let control = Color(nsColor: .tertiarySystemFill)
    static let surface = Color(nsColor: .underPageBackgroundColor)
  #endif
}
