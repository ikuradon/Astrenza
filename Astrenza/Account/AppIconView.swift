import AstrenzaDesign
import SwiftUI
import UIKit

/// The icons the home screen can show (docs/spec.md, "Icon and colour"). The raw value is the name of the Icon Composer
/// document: `AppIcon.icon` is the app's own, the others lie in `AlternateIcons/` and are named in
/// `Config/Signing.xcconfig` as well, without which iOS does not know them.
enum AppIcon: String, CaseIterable {
  case pixelPlanet = "AppIcon"
  case stripedPlanet = "StripedPlanet"
  case ringedLetter = "RingedLetter"
  case comet = "Comet"
  case sunrise = "Sunrise"
  case speechBubble = "SpeechBubble"

  /// What iOS calls it: the app's own icon has no name there.
  var alternateName: String? { self == .pixelPlanet ? nil : rawValue }

  init(alternateName: String?) {
    self = alternateName.flatMap(AppIcon.init(rawValue:)) ?? .pixelPlanet
  }

  /// The document as Icon Composer draws it at 60 points, light and dark. An app cannot draw an icon document itself.
  var picture: String { "AppIcons/\(self == .pixelPlanet ? Self.own : rawValue)" }

  /// The document of the app's own icon, as the build named it: a Debug build is an app of its own, with the same planet
  /// in other colours (decision 0019).
  private static let own: String = {
    let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
    let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
    return primary?["CFBundleIconName"] as? String ?? pixelPlanet.rawValue
  }()

  var title: LocalizedStringKey {
    switch self {
    case .pixelPlanet: "Pixel planet"
    case .stripedPlanet: "Striped planet"
    case .ringedLetter: "Ringed A"
    case .comet: "Comet"
    case .sunrise: "Sunrise"
    case .speechBubble: "Speech bubble"
    }
  }
}

/// The settings' way to it, with the icon the app has now.
struct AppIconLink: View {
  @State private var shown = AppIcon.pixelPlanet
  @ScaledMetric(relativeTo: .body) private var size = 28.0

  var body: some View {
    SettingsLink(.appIcon, "App icon", systemImage: "app") {
      Image(shown.picture).resizable().frame(width: size, height: size).accessibilityLabel(Text(shown.title))
    }
    // Also when its page closes.
    .onAppear { shown = AppIcon(alternateName: UIApplication.shared.alternateIconName) }
  }
}

/// The settings' "App icon": a tap on one makes it the app's. iOS keeps the choice, and says itself that it changed.
struct AppIconView: View {
  @State private var shown = AppIcon(alternateName: UIApplication.shared.alternateIconName)
  @State private var isChanging = false
  @State private var isRefused = false

  var body: some View {
    Form {
      Section {
        ForEach(AppIcon.allCases, id: \.self) { icon in
          Button {
            Task { await choose(icon) }
          } label: {
            AppIconRow(icon: icon, isShown: icon == shown)
          }
          .accessibilityAddTraits(icon == shown ? .isSelected : [])
          .accessibilityIdentifier("appIcon.\(icon.rawValue)")
        }
        .disabled(isChanging)
      } note: {
        if isRefused {
          ProblemLine(Text("The icon was not changed. Try again."), letters: .detail)
            .accessibilityIdentifier("appIcon.problem")
        }
      }
    }
    .navigationTitle("App icon")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func choose(_ icon: AppIcon) async {
    guard icon != shown else { return }
    isChanging = true
    do {
      try await UIApplication.shared.setAlternateIconName(icon.alternateName)
      isRefused = false
    } catch {
      isRefused = true
    }
    shown = AppIcon(alternateName: UIApplication.shared.alternateIconName)
    isChanging = false
  }
}

private struct AppIconRow: View {
  let icon: AppIcon
  let isShown: Bool

  var body: some View {
    HStack(spacing: 16) {
      Image(icon.picture)
        .accessibilityHidden(true)
      // The colour itself: in a button, the primary style is the tint.
      Text(icon.title).foregroundStyle(Color.primary)
      Spacer(minLength: 0)
      if isShown {
        Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
      }
    }
  }
}
