import AstrenzaDesign
import SwiftUI
import TimelineSources

/// A field that keeps no private key: a text that is or could be one leaves it at once, and what stood there before it
/// was typed comes back.
struct KeylessField<Field: View>: View {
  @Binding var text: String
  var instead = ""
  /// What is taken for a private key.
  var refuses: (String) -> Bool = SearchTerm.refusesToKeep
  @ViewBuilder let field: Field
  /// Counts the keys taken out of the field: a new field forgets what the old one could undo to.
  @State private var keysTaken = 0
  @State private var tookKey = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      field.id(keysTaken)
      if tookKey {
        ProblemLine(
          Text("That could be a private key. It was taken out of the field and not kept. Never give it to anyone."),
          kind: .refused
        )
        .accessibilityIdentifier("timelines.keyRefused")
      }
    }
    .onChange(of: text) { _, new in
      if refuses(new) {
        (text, tookKey, keysTaken) = (instead, true, keysTaken + 1)
      } else if new != instead {
        tookKey = false
      }
    }
  }
}
