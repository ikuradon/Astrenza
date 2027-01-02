import AstrenzaDesign
import HomeTimeline
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// The scan row (decision 0005, "The window's shape"): the stored posts between the newest page and the posts around the
/// saved one, "Show N more posts". The gap row's fixed height whatever its count and load (idle, loading, failed with a
/// reason), so a tap, a recount and the end of a load change no height; the label scales down rather than wrapping.
struct HomeScanRowContent: View {
  let id: TimelineRowID
  let scan: HomeScan
  /// The end a tap loads where the row is now (`TimelineRowModel.loadEnd`).
  let end: HomeLoadEnd
  @Environment(\.timelineGapAction) private var action
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.homeGapRowHeight

  var body: some View {
    Button {
      action.handler(id)
    } label: {
      LoadRow(
        Text(verbatim: scan.label), note: scan.reason.map { Text(verbatim: $0) }, height: height,
        takesTap: scan.load != .loading
      ) {
        if scan.load == .loading {
          LoadingPlanet(size: .small).accessibilityHidden(true)
        } else {
          Image(systemName: end.arrow)
        }
      }
    }
    .buttonStyle(.quiet(.row))
    .disabled(scan.load == .loading)
    .accessibilityIdentifier("timeline.scan")
  }
}
