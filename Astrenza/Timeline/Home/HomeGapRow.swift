import HomeTimeline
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

extension HomeLoadEnd {
  /// The arrow of a load row whose tap loads this end (spec H4): up for the older end, whose posts land below the row and
  /// push it up, down for the newer end.
  var arrow: String { self == .older ? "arrow.up.circle" : "arrow.down.circle" }
}

/// A home gap row: a fixed height whatever its state (idle, loading, failed with a reason, loaded, its authors
/// unreachable), so a tap and its end change no height (decision 0002, UX-3).
struct HomeGapRowContent: View {
  let id: TimelineRowID
  let gap: HomeGap
  /// The end a tap loads where the row is now (`TimelineRowModel.loadEnd`).
  let end: HomeLoadEnd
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
          } else if case .unreachable(let people) = gap.load {
            Image(systemName: "exclamationmark.circle")
            Text(Self.unreachableLabel(people))
          } else {
            Image(systemName: end.arrow)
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
    .disabled(!isTappable)
    .accessibilityIdentifier("timeline.gap")
  }

  /// Idle or failed: a row that loads, waits to leave or can't load now does nothing on a tap.
  private var isTappable: Bool {
    switch gap.load {
    case .idle, .failed: true
    case .loading, .loaded, .unreachable: false
    }
  }

  /// "Posts from N people can't be loaded right now": the row leaves because their relays are all down.
  static func unreachableLabel(_ people: Int) -> String {
    people == 1
      ? String(localized: "Posts from 1 person can't be loaded right now")
      : String(localized: "Posts from \(people) people can't be loaded right now")
  }

  /// The failed load's reason; a blank line otherwise (the space is reserved).
  private var reason: String {
    if case .failed(let reason) = gap.load { return reason }
    return " "
  }
}
