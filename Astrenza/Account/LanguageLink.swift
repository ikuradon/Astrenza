import AstrenzaDesign
import SwiftUI
import UIKit

/// The language the app speaks. iOS keeps one for each app, so the row leads to the app's page there: a switch of our
/// own could say something else than iOS does.
struct LanguageLink: View {
  @Environment(\.openURL) private var openURL

  var body: some View {
    Button {
      if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    } label: {
      LabeledContent {
        // The colour itself: in a button, the secondary style is a tint.
        Text(verbatim: Self.current).foregroundStyle(.textSecondary)
      } label: {
        SettingsLabel("Language", systemImage: "globe")
      }
    }
    .accessibilityHint("Opens the settings of the iPhone")
    .accessibilityIdentifier("settings.language")
  }

  private static var current: String {
    let language = Bundle.main.preferredLocalizations.first ?? "en"
    return Locale(identifier: language).localizedString(forLanguageCode: language) ?? language
  }
}
