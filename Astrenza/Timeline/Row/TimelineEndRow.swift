import AstrenzaDesign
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
  @Environment(\.firstPosts) private var firstPosts
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.homeGapRowHeight

  var body: some View {
    let share = end.isLoading ? LoadingShare(firstPosts?.answers) : nil
    Button {
      action.handler(id)
    } label: {
      LoadRow(
        Text(verbatim: end.label), note: end.reason(narrowedTo: narrowedTo).map { Text(verbatim: $0) }, height: height,
        takesTap: end.isTappable
      ) {
        switch end {
        case .loading, .loadingPartly, .people(_, loading: true):
          LoadingPlanet(size: .small, share: share).accessibilityHidden(true)
        case .people(.namesNobody, _): Image(systemName: "person.2.slash")
        case .more, .quiet, .people(_, loading: false): Image(systemName: "arrow.down.circle")
        case .failed, .exhausted: Image(systemName: "arrow.clockwise")
        }
      }
    }
    .buttonStyle(.quiet(.row))
    .disabled(!end.isTappable)
    .accessibilityValue(share)
    .accessibilityIdentifier("timeline.end")
  }
}
