import SwiftUI

/// Baseline without any anchoring: `ScrollView` + `LazyVStack`. Expected to fail the anchor probe
/// when rows above the viewport grow; used to prove the probe is sensitive.
struct NaiveTimelineList: View {
  let store: TimelineStore

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(store.rows) { row in
          TimelineRowView(row: row)
          Divider()
        }
      }
    }
    .accessibilityIdentifier("timeline.list")
  }
}
