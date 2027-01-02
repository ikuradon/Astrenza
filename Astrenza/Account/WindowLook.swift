import AstrenzaDesign
import SwiftUI
import UIKit

extension View {
  /// Gives the whole app the appearance, the text size and the accent chosen under "Display".
  func looks(as preferences: AppPreferences) -> some View {
    environment(\.rowLook, preferences.shownRows)
      // The window's trait alone reaches what stands under an open sheet only once that is gone.
      .environment(\.accent, preferences.accent)
      .background {
        WindowLook(look: AppLook(preferences)).accessibilityHidden(true)
      }
  }
}

/// What a window of the app says of its look to everything in it (decision 0015).
struct AppLook: Equatable {
  let style: UIUserInterfaceStyle
  /// Nil: iOS's.
  let textSize: DynamicTypeSize?
  let accent: Accent

  @MainActor init(_ preferences: AppPreferences) {
    (style, textSize, accent) = (preferences.appearance.style, preferences.textSize, preferences.accent)
  }

  /// From there it reaches everything over the window too, the sheets, the alerts, the menus and the bars, and all of them
  /// follow iOS again when nothing is chosen. An open sheet gets no later change of a `preferredColorScheme`, and the bars
  /// and alerts no `dynamicTypeSize` of a view.
  @MainActor func set(on window: UIWindow) {
    if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
    if let textSize {
      window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(textSize)
    } else if window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) {
      window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
    }
    window.traitOverrides.accent = accent
    // One colour for all accents: it asks the trait.
    window.tintColor = .appAccent
  }
}

private struct WindowLook: UIViewRepresentable {
  let look: AppLook

  func makeUIView(context: Context) -> WindowLookView { WindowLookView(look) }
  func updateUIView(_ view: WindowLookView, context: Context) { view.look = look }
}

private final class WindowLookView: UIView {
  var look: AppLook { didSet { if look != oldValue { apply() } } }

  init(_ look: AppLook) {
    self.look = look
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

  /// Before the first frame, so that nothing is drawn in another look first.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    apply()
  }

  private func apply() { if let window { look.set(on: window) } }
}
