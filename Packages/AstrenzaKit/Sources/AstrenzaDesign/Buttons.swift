import SwiftUI

#if canImport(UIKit)
  import UIKit
#endif

/// What a button is for. There are these four and no more (docs/design-system.md, "Buttons"): each has one look, one
/// while it is pressed, one while it is off, and one tap for the finger.
public enum ButtonKind: String, CaseIterable, Sendable {
  /// What the screen is there for.
  case main
  /// Everything else.
  case quiet
  /// It takes something away. No screen chooses it: a button whose role is `.destructive` is of this kind.
  case destroys
  /// A sign that is known without words, in a bar of ours or over a picture.
  case sign

  /// Whether a tap on a button is felt. The app answers from its settings.
  @MainActor public static var isFelt: @MainActor () -> Bool = { false }

  /// The tap of this kind. A button of a kind gives it by itself: only what cannot be one asks here.
  @MainActor public func feel() {
    #if canImport(UIKit)
      guard Self.isFelt() else { return }
      switch self {
      case .main: Self.medium.impactOccurred()
      case .quiet: Self.light.impactOccurred()
      case .destroys: Self.rigid.impactOccurred()
      case .sign: Self.light.impactOccurred(intensity: 0.7)
      }
    #endif
  }

  #if canImport(UIKit)
    @MainActor private static let medium = UIImpactFeedbackGenerator(style: .medium)
    @MainActor private static let light = UIImpactFeedbackGenerator(style: .light)
    @MainActor private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
  #endif

  /// How much is left of a button that is pressed, and of one that is off.
  public static let pressed = 0.5
  public static let off = 0.4
}

/// The place a button has, and with it its shape and size.
public enum ButtonForm: String, CaseIterable, Sendable {
  /// Words in the app's colour, or a sign in it, that stand alone: they take taps on `Tap.usual` around their middle.
  case words
  /// The same between other lines, where it must not take their taps: as large as its label, which says how much that is.
  case inLine
  /// A row as wide as its list (`LoadRow`), which says itself when it takes no tap.
  case row
  /// As wide as its words, beside something else or at the end of some lines.
  case capsule
  /// As wide as the page, at its end.
  case wide
  /// A sign on a disc.
  case round
  /// The same over a list, larger: it is alone there, and the thumb looks for it.
  case floating
}

/// A button of one of the four kinds: `.buttonStyle(.main)`, `.quiet`, `.sign`, each also in another form, as
/// `.quiet(.capsule)`.
public struct KindButtonStyle: PrimitiveButtonStyle {
  let kind: ButtonKind
  let form: ButtonForm
  var isChosen = false

  public func makeBody(configuration: Configuration) -> some View {
    let kind = configuration.role == .destructive ? .destroys : kind
    // A button within the button: only this way the style hears of the tap, and not of a finger that went on to scroll.
    Button(role: configuration.role) {
      kind.feel()
      configuration.trigger()
    } label: {
      configuration.label
    }
    .buttonStyle(KindLook(kind: kind, form: form, isChosen: isChosen))
  }
}

/// The look of a sign in a line (`.sign(.inLine)`) without its tap, and as strong while it is off: for the bar under every
/// post, where a button within each button made a row a tenth dearer to draw. Whoever uses it gives the tap in the
/// button's action (`ButtonKind.feel`).
public struct BareSignStyle: ButtonStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label.contentShape(.rect).opacity(configuration.isPressed ? ButtonKind.pressed : 1)
  }
}

extension PrimitiveButtonStyle where Self == KindButtonStyle {
  public static var main: Self { .main(.capsule) }
  public static func main(_ form: ButtonForm) -> Self { Self(kind: .main, form: form) }
  public static var quiet: Self { .quiet(.words) }
  /// `isChosen`: one of several beside each other, and the one that counts.
  public static func quiet(_ form: ButtonForm, isChosen: Bool = false) -> Self {
    Self(kind: .quiet, form: form, isChosen: isChosen)
  }
  public static var sign: Self { .sign(.inLine) }
  /// In another form it stands over a picture.
  public static func sign(_ form: ButtonForm) -> Self { Self(kind: .sign, form: form) }
}

/// How high the buttons are that have a ground of their own.
public enum ButtonSize {
  /// A capsule, as high as what it stands beside. It takes taps on `Tap.usual`.
  public static let capsule: CGFloat = 34
  public static let wide: CGFloat = 50
  public static let round = Tap.usual.side
  public static let floating: CGFloat = 56
}

private struct KindLook: ButtonStyle {
  let kind: ButtonKind
  let form: ButtonForm
  let isChosen: Bool
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    shaped(configuration.label)
      .opacity(configuration.isPressed ? ButtonKind.pressed : isEnabled || form == .row ? 1 : ButtonKind.off)
  }

  @ViewBuilder private func shaped(_ label: Configuration.Label) -> some View {
    switch form {
    case .words: coloured(label).contentShape(TapPlace())
    case .inLine, .row: coloured(label).contentShape(.rect)
    case .capsule:
      label
        .font(.role(.control))
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.page)
        .padding(.vertical, Space.small)
        .frame(minHeight: ButtonSize.capsule)
        .foregroundStyle(words)
        .background(ground, in: .rect(cornerRadius: Corner.bubble))
        .overlay { if isChosen { RoundedRectangle(cornerRadius: Corner.bubble).strokeBorder(.tint, lineWidth: 2) } }
        .contentShape(TapPlace())
    case .wide:
      label
        .font(.role(.action))
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.page)
        .padding(.vertical, Space.roomy)
        .frame(maxWidth: .infinity, minHeight: ButtonSize.wide)
        .foregroundStyle(words)
        .background(ground, in: .rect(cornerRadius: ButtonSize.wide / 2))
        .contentShape(.rect(cornerRadius: ButtonSize.wide / 2))
    case .round: disc(label, side: ButtonSize.round, sign: 18)
    case .floating:
      // Apart from the posts that pass under it.
      disc(label, side: ButtonSize.floating, sign: 22).shadow(color: .black.opacity(0.2), radius: 5, y: 2)
    }
  }

  /// Its size does not follow the text's, as that of the buttons in the system's bars.
  private func disc(_ label: Configuration.Label, side: CGFloat, sign: CGFloat) -> some View {
    label
      .labelStyle(.iconOnly)
      .font(.system(size: sign, weight: .semibold))
      .frame(width: side, height: side)
      .foregroundStyle(words)
      .background(ground, in: .circle)
      .contentShape(.circle)
  }

  /// A bare sign has the colour of the bar it stands in, which `.foreground` is not: that is the system's black or white.
  @ViewBuilder private func coloured(_ label: Configuration.Label) -> some View {
    if kind == .sign { label } else { label.foregroundStyle(words) }
  }

  private var hasGround: Bool { [.capsule, .wide, .round, .floating].contains(form) }

  private var words: AnyShapeStyle {
    switch (kind, hasGround) {
    case (.destroys, _): AnyShapeStyle(.red)
    case (.main, true), (.sign, _): AnyShapeStyle(.white)
    // On a grey ground the app's colour would be too pale for letters.
    case (.quiet, true): AnyShapeStyle(.primary)
    case (.main, false), (.quiet, false): AnyShapeStyle(.tint)
    }
  }

  private var ground: AnyShapeStyle {
    switch kind {
    case .main: AnyShapeStyle(.accentFill)
    case .quiet, .destroys: isChosen ? .ownMark : AnyShapeStyle(.control)
    case .sign: AnyShapeStyle(.overPicture)
    }
  }
}

/// The place that takes the taps of something smaller than `Tap.usual`: as large as that, around its middle, without
/// taking room from what is beside it.
struct TapPlace: Shape {
  func path(in rect: CGRect) -> Path {
    let (width, height) = (max(rect.width, Tap.usual.side), max(rect.height, Tap.usual.side))
    return Path(CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
  }
}

/// The main button of a sheet, at the right of its bar: iOS draws it there, in the colour of the kind.
public struct MainBarButton<Label: View>: View {
  let action: () -> Void
  let label: Label

  public init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
    (self.action, self.label) = (action, label())
  }

  public var body: some View {
    Button {
      ButtonKind.main.feel()
      action()
    } label: {
      label
    }
    .buttonStyle(.glassProminent)
    .tint(.accentFill)
  }
}

extension MainBarButton where Label == Text {
  public init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
    self.init(action: action) { Text(title) }
  }
}
