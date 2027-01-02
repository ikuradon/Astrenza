import AstrenzaDesign
import SwiftUI

/// The words of a content warning above what it covered, once that is open: by a tap, or from the start
/// (`AppPreferences.opensWarnings`).
struct OpenWarningLine: View {
  let warning: String
  /// The opened post of a detail says all of it.
  var isWhole = false

  var body: some View {
    let words: LocalizedStringKey = warning.isEmpty ? "Content warning" : "Content warning: \(warning)"
    Label(words, systemImage: "eye")
      .font(.role(.detail))
      .foregroundStyle(.textSecondary)
      .lineLimit(isWhole ? nil : 1)
      .fixedSize(horizontal: false, vertical: true)
      // The symbol says "Show" by itself.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(words)
      .accessibilityIdentifier("row.warning")
  }
}
