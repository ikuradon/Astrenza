import Foundation
import SwiftUI
import TimelineSpikeKit

/// A gap row of the home timeline (decision 0002, UX-3 "Gap load"): a range of the window some relay has not given
/// yet (the sync's gaps), shown at the oldest end of its range, so the posts of the range already stored sit above it
/// and the posts a load brings land above it too. Tapping it loads the range from its newer side; it stays below them
/// while more remains.
struct HomeGap: Hashable, Sendable {
  enum Load: Hashable, Sendable {
    case idle
    case loading
    /// The last load failed or stalled: tappable again, with a short reason.
    case failed(String)
    /// The load closed the gap, and the row waits to leave (it is the last row: leaving now would shorten the list
    /// under the reader).
    case loaded
  }

  /// The missing range, in Unix seconds.
  var range: ClosedRange<Int64>
  var load = Load.idle

  /// The row's id: by the oldest end of its range, which a load from the newer side does not move.
  static func rowID(lowerBound: Int64) -> TimelineRowID { TimelineRowID("gap-\(lowerBound)") }

  /// The lower bound of a gap row's id (`nil` for any other row).
  static func lowerBound(of id: TimelineRowID) -> Int64? {
    guard id.rawValue.hasPrefix("gap-") else { return nil }
    return Int64(id.rawValue.dropFirst(4))
  }

  /// "Load posts from 12:10 to 13:40" in the reader's locale and time zone; the date shows when the range does not end
  /// today or spans days.
  static func label(_ range: ClosedRange<Int64>, now: Date = Date(), calendar: Calendar = .current) -> String {
    let from = Date(timeIntervalSince1970: TimeInterval(range.lowerBound))
    let to = Date(timeIntervalSince1970: TimeInterval(range.upperBound))
    let sameDay = calendar.isDate(from, inSameDayAs: to) && calendar.isDate(to, inSameDayAs: now)
    let style: Date.FormatStyle = sameDay ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
    return String(localized: "Load posts from \(from.formatted(style)) to \(to.formatted(style))")
  }
}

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
