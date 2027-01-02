import AstrenzaDesign
import SwiftUI
import UIKit

/// The account's tabs in the user's order, and among them the button for a new post when it stands in the bar (decision
/// 0021).
struct AccountTabBar<Screen: View>: View {
  let tabs: AccountTabsModel
  let preferences: AppPreferences
  @ViewBuilder let screen: (AccountTabsModel.Tab) -> Screen
  @Environment(\.accent) private var accent
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let places = TabOrder.bar(preferences.tabs, preferences.composePlace)
    TabView(
      selection: Binding {
        BarPlace.tab(tabs.shownTab)
      } set: { place in
        if case .tab(let tab) = place { tabs.tapped(tab) } else { compose() }
      }
    ) {
      ForEach(places, id: \.self) { place in
        switch place {
        case .tab(let tab):
          Tab(tab.title, systemImage: tab.symbol, value: place) {
            // Home is there from the start and as long as the bar.
            if tab == .home {
              screen(tab).background { BarGate(button: places.firstIndex(of: .compose), press: compose) }
            } else {
              screen(tab)
            }
          }
          .badge(tabs.badge(of: tab).map { Text(verbatim: $0) })
          // The badge alone is not read out.
          .accessibilityValue(tabs.spokenBadge(of: tab) ?? Text(verbatim: ""))
        case .compose:
          Tab(value: place) {
            // Never shown.
            Color.clear
          } label: {
            Image(uiImage: disc)
          }
          .accessibilityLabel(Text("New post"))
        }
      }
    }
    .onChange(of: preferences.composePlace.missing) { tabs.barChanged() }
  }

  private func compose() { tabs.session.writer.compose(at: .newPost) }

  /// The bar would draw a symbol in its own colours.
  private var disc: UIImage {
    ComposeDisc.image(accent.fill.value(isDark: colorScheme == .dark, isStrong: contrast == .increased))
  }
}

/// The button as an image, as large as the bar has room for.
@MainActor
private enum ComposeDisc {
  private static let side: CGFloat = 44
  /// Another image would be another item of the bar.
  private static var drawn: [UInt32: UIImage] = [:]

  static func image(_ color: UInt32) -> UIImage {
    if let image = drawn[color] { return image }
    let sign = UIImage(
      systemName: ComposeSign.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
    )?.withTintColor(.white, renderingMode: .alwaysOriginal)
    let ground = Shade(light: color, dark: color, strongLight: color, strongDark: color).uiColor
    let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
      ground.setFill()
      context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
      // As `ComposeSign` has it.
      if let sign { sign.draw(at: CGPoint(x: (side - sign.size.width) / 2, y: (side - sign.size.height) / 2 - 1)) }
    }.withRenderingMode(.alwaysOriginal)
    drawn[color] = image
    return image
  }
}

/// Refuses the choice of the button before iOS makes it. Refused in the selection's binding alone, the button's own empty
/// screen shows for some frames (decision 0021).
private struct BarGate: UIViewControllerRepresentable {
  /// Its place in the bar, from the left.
  let button: Int?
  let press: @MainActor () -> Void

  func makeUIViewController(context: Context) -> Finder { Finder() }

  func updateUIViewController(_ finder: Finder, context: Context) {
    (finder.keeper.button, finder.keeper.press) = (button, press)
    finder.install()
  }

  /// In a tab, and so below the controller of the bar.
  final class Finder: UIViewController {
    let keeper = Keeper()

    override func viewIsAppearing(_ animated: Bool) {
      super.viewIsAppearing(animated)
      install()
    }

    func install() { if let tabBarController { keeper.stand(before: tabBarController) } }
  }

  /// Stands before the delegate SwiftUI gave the controller, which goes on hearing everything.
  final class Keeper: NSObject, UITabBarControllerDelegate {
    var button: Int?
    var press: @MainActor () -> Void = {}
    /// Read where UIKit asks for it, which is on the main thread.
    nonisolated(unsafe) private weak var swiftUI: (any UITabBarControllerDelegate)?

    func stand(before controller: UITabBarController) {
      guard controller.delegate !== self else { return }
      swiftUI = controller.delegate
      controller.delegate = self
    }

    func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
      if let button, controller.tabs.firstIndex(of: tab) == button {
        press()
        return false
      }
      return swiftUI?.tabBarController?(controller, shouldSelectTab: tab) ?? true
    }

    override nonisolated func responds(to selector: Selector?) -> Bool {
      super.responds(to: selector) || swiftUI?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector?) -> Any? { swiftUI }
  }
}
