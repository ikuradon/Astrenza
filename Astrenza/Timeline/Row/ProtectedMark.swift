import AstrenzaDesign
import SwiftUI

/// Before the time of a protected post (docs/spec.md, "Protected posts"), in a line of a fixed height. It is of the event
/// itself, so it is there from the first drawing.
struct ProtectedMark: View {
  static let symbol = "shield.lefthalf.filled"

  var body: some View {
    Image(systemName: Self.symbol)
      .font(.role(.smallest))
      .foregroundStyle(.textSecondary)
      // As the time beside it.
      .grows(to: .overlay)
      .accessibilityLabel(Text("Protected", comment: "A post its author does not want others to pass on"))
      .accessibilityIdentifier("row.protected")
  }

  /// Why such a post cannot be reposted.
  static var refusal: String { WriteProblem.refused(.protected).message }
}
