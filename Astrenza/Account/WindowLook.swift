import SwiftUI
import UIKit

extension View {
  /// Gives the whole app the appearance and the text size chosen under "Display".
  func looks(as preferences: AppPreferences) -> some View {
    environment(\.rowLook, preferences.rows)
      .background {
        WindowLook(style: preferences.appearance.style, textSize: preferences.textSize).accessibilityHidden(true)
      }
  }
}

/// Sets both on the app's window (decision 0015). From there they reach everything over it too, the sheets, the alerts,
/// the menus and the bars, and all of them follow iOS again when nothing is chosen. An open sheet gets no later change of
/// a `preferredColorScheme`, and the bars and alerts no `dynamicTypeSize` of a view.
private struct WindowLook: UIViewRepresentable {
  let style: UIUserInterfaceStyle
  let textSize: DynamicTypeSize?

  func makeUIView(context: Context) -> WindowLookView { WindowLookView() }
  func updateUIView(_ view: WindowLookView, context: Context) { view.look = (style, textSize) }
}

private final class WindowLookView: UIView {
  var look: (style: UIUserInterfaceStyle, textSize: DynamicTypeSize?) = (.unspecified, nil) { didSet { apply() } }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

  /// Before the first frame, so that nothing is drawn in another look first.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    apply()
  }

  private func apply() {
    guard let window else { return }
    if window.overrideUserInterfaceStyle != look.style { window.overrideUserInterfaceStyle = look.style }
    if let size = look.textSize.map(UIContentSizeCategory.init) {
      window.traitOverrides.preferredContentSizeCategory = size
    } else if window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) {
      window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
    }
  }
}
