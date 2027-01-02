import AstrenzaDesign
import SwiftUI
import UIKit

/// The account's tabs in the user's order, and among them the button for a new post when it stands in the bar (decision
/// 0021).
struct AccountTabBar<Screen: View>: View {
  let tabs: AccountTabsModel
  let preferences: AppPreferences
  @ViewBuilder let screen: (AccountTabsModel.Tab) -> Screen

  var body: some View {
    TabsInBar(tabs: tabs, bar: tabs.bar, screen: screen)
      // Another bar for another choice, never the same one with its tabs changed: iOS hangs or ends the app then.
      .id(tabs.bar)
      .onChange(of: TabOrder.bar(preferences.tabs, preferences.composePlace), initial: true) { tabs.barChanged() }
  }
}

/// One bar, which holds the same as long as it is there.
private struct TabsInBar<Screen: View>: View {
  let tabs: AccountTabsModel
  let bar: [BarPlace]
  @ViewBuilder let screen: (AccountTabsModel.Tab) -> Screen
  @State private var gate = BarGate()
  @State private var fold = BarFold()
  @Environment(\.accent) private var accent
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    TabView(
      selection: Binding {
        BarPlace.tab(tabs.shownTab)
      } set: { place in
        if case .tab(let tab) = place { tabs.tapped(tab) } else { compose() }
      }
    ) {
      ForEach(bar, id: \.self) { place in
        switch place {
        case .tab(let tab):
          Tab(tab.title, systemImage: tab.symbol, value: place) {
            // In every tab: each is made when it is shown first, and Home need not be the first.
            screen(tab).environment(\.barFold, fold).background { BarFinder(found: found) }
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
  }

  private func found(_ controller: UITabBarController) {
    fold.controller = controller
    guard let button = bar.firstIndex(of: .compose) else { return }
    (gate.button, gate.press) = (button, compose)
    gate.stand(before: controller)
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
/// screen shows for some frames (decision 0021). It stands before the delegate SwiftUI gave the controller of the bar,
/// which goes on hearing everything.
private final class BarGate: NSObject, UITabBarControllerDelegate {
  /// Its place in the bar, from the left.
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

/// Finds the controller of the bar: it is in a tab, and so below that one.
private struct BarFinder: UIViewControllerRepresentable {
  let found: @MainActor (UITabBarController) -> Void

  func makeUIViewController(context: Context) -> Finder { Finder(found) }

  func updateUIViewController(_ finder: Finder, context: Context) {
    finder.found = found
    finder.look()
  }

  final class Finder: UIViewController {
    var found: @MainActor (UITabBarController) -> Void

    init(_ found: @escaping @MainActor (UITabBarController) -> Void) {
      self.found = found
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewIsAppearing(_ animated: Bool) {
      super.viewIsAppearing(animated)
      look()
    }

    func look() { if let tabBarController { found(tabBarController) } }
  }
}
