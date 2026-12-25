import SwiftUI
import TimelineSources

extension View {
  /// Says over the top of this list what a pull came to when it brought nothing to show (docs/spec.md, "A pull").
  func saysWhatPullsBrought(_ pulls: ListPulls?, belowPill: Bool = false) -> some View {
    overlay(alignment: .top) { if let pulls { PullLine(pulls: pulls, belowPill: belowPill) } }
  }
}

/// "Nothing new", "No relay answered" or "No network", for a moment: an overlay, so it moves nothing, and a tap goes
/// through it.
private struct PullLine: View {
  let pulls: ListPulls
  /// The unread pill lies at the right of the same place, and long words would reach under it.
  let belowPill: Bool
  @ScaledMetric(relativeTo: .footnote) private var pillHeight = 34

  /// Something may come right after a pull that brought nothing: then the pill says it.
  private var said: PullResult? { belowPill && pulls.said == .nothingNew ? nil : pulls.said }

  var body: some View {
    ZStack {
      if let said {
        Text(said.text)
          .font(.footnote.weight(.semibold))
          .multilineTextAlignment(.center)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(.regularMaterial, in: .rect(cornerRadius: 16))
          .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
          .padding(.top, belowPill ? pillHeight + 8 : 8)
          .padding(.horizontal, 12)
          .accessibilityIdentifier("list.pullLine")
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: said)
    .allowsHitTesting(false)
    .onChange(of: pulls.said) { _, said in
      if let said { AccessibilityNotification.Announcement(said.text).post() }
    }
  }
}
