import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// The tap on a gap row (set by the list from its source; rows are hosted by UIKit cells, so it is passed explicitly
/// like the row activation).
struct TimelineGapAction: Sendable {
  let handler: @MainActor @Sendable (TimelineRowID) -> Void

  static let none = TimelineGapAction { _ in }
}

extension EnvironmentValues {
  @Entry var timelineGapAction = TimelineGapAction.none
}

/// A home gap row: a fixed height whatever its state (idle, loading, failed with a reason, loaded), so a tap and its
/// end change no height (decision 0002, UX-3).
struct HomeGapRowContent: View {
  let id: TimelineRowID
  let gap: HomeGap
  @Environment(\.timelineGapAction) private var action
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.homeGapRowHeight

  var body: some View {
    Button {
      action.handler(id)
    } label: {
      VStack(spacing: 2) {
        HStack(spacing: 6) {
          if gap.load == .loading {
            ProgressView().controlSize(.small)
            Text("Loading posts…")
          } else if gap.load == .loaded {
            Image(systemName: "checkmark.circle")
            Text("All posts of this range loaded")
          } else {
            Image(systemName: "arrow.down.circle")
            Text(verbatim: HomeGap.label(gap.range))
          }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.tint)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        Text(verbatim: reason)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(0.7)
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
    }
    .buttonStyle(.plain)
    .disabled(gap.load == .loading || gap.load == .loaded)
    .accessibilityIdentifier("timeline.gap")
  }

  /// The failed load's reason; a blank line otherwise (the space is reserved).
  private var reason: String {
    if case .failed(let reason) = gap.load { return reason }
    return " "
  }
}
