import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// The last row of Home and of a profile: what loading older posts is doing (`TimelineEnd`), and a button where a tap
/// loads or tries again. A fixed height whatever it says, so a load and its end move nothing.
struct TimelineEndRowContent: View {
  let id: TimelineRowID
  let end: TimelineEnd
  /// Which posts the timeline is about (`TimelineRowModel.narrowedTo`).
  let narrowedTo: String?
  @Environment(\.timelineGapAction) private var action
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.homeGapRowHeight

  var body: some View {
    Button {
      action.handler(id)
    } label: {
      VStack(spacing: 2) {
        HStack(spacing: 6) {
          switch end {
          case .loading, .loadingPartly, .people(_, loading: true):
            LoadingPlanet(size: .small).accessibilityHidden(true)
          case .people(.namesNobody, _): Image(systemName: "person.2.slash")
          case .more, .quiet, .people(_, loading: false): Image(systemName: "arrow.down.circle")
          case .failed, .exhausted: Image(systemName: "arrow.clockwise")
          }
          Text(verbatim: end.label)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(end.isTappable ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        // A blank line keeps the reason's place.
        Text(verbatim: end.reason(narrowedTo: narrowedTo) ?? " ")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .padding(.horizontal, 12)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(!end.isTappable)
    .accessibilityIdentifier("timeline.end")
  }
}
