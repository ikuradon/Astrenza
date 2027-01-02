import AstrenzaDesign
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
      LoadRow(title, note: reason.map { Text(verbatim: $0) }, height: height, takesTap: isTappable) {
        if gap.load == .loading {
          LoadingPlanet(size: .small).accessibilityHidden(true)
        } else if gap.load == .loaded {
          Image(systemName: "checkmark.circle")
        } else if gap.load.unreachableLabel != nil {
          Image(systemName: "exclamationmark.circle")
        } else {
          Image(systemName: end.arrow)
        }
      }
    }
    .buttonStyle(.quiet(.row))
    .disabled(!isTappable)
    .accessibilityIdentifier("timeline.gap")
  }

  private var title: Text {
    switch gap.load {
    case .loading: Text("Loading posts…")
    case .loaded: Text("All posts of this range loaded")
    case .idle, .failed, .unreachable, .relaysUnreachable:
      Text(verbatim: gap.load.unreachableLabel ?? HomeGap.label(gap.range))
    }
  }

  /// Idle or failed: a row that loads, waits to leave or can't load now does nothing on a tap.
  private var isTappable: Bool {
    switch gap.load {
    case .idle, .failed: true
    case .loading, .loaded, .unreachable, .relaysUnreachable: false
    }
  }

  /// The failed load's reason.
  private var reason: String? {
    if case .failed(let reason) = gap.load { reason } else { nil }
  }
}
