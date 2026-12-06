import SwiftUI
import TimelineSpikeKit

/// Negative control without any anchoring or offset compensation: `ScrollView` + `LazyVStack`, no
/// `scrollPosition` binding (that would let SwiftUI anchor). Expected to fail the anchor probe when
/// rows above the reading position grow or are inserted, and to pass when nothing changes height.
///
/// Restore requests are honoured only at row level (`ScrollViewReader.scrollTo(id, anchor: .top)`,
/// the offset is ignored), and the reported reading anchor is the top anchor at the end of a scroll.
struct NaiveTimelineList: View {
  let store: TimelineStore

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(store.rows) { row in
            VStack(spacing: 0) {
              TimelineRowView(row: row)
              Divider()
            }
          }
        }
        // Height changes and inserts are never animated.
        .transaction { $0.disablesAnimations = true }
      }
      .onChange(of: store.pendingRestore, initial: true) { _, anchor in
        guard let anchor else { return }
        Task { @MainActor in
          // A far jump in a lazy stack lands on estimated heights; repeat until the row is at the top.
          for _ in 0..<40 {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { proxy.scrollTo(anchor.rowID, anchor: .top) }
            try? await Task.sleep(for: .milliseconds(50))
            if isAtTop(anchor.rowID) { break }
          }
          store.readingAnchor = TimelineAnchor(rowID: anchor.rowID, offset: 0)
          store.didRestore()
        }
      }
      .onScrollPhaseChange { _, phase in
        if phase == .idle { reportReadingAnchor() }
      }
    }
    .accessibilityIdentifier("timeline.list")
  }

  private func isAtTop(_ rowID: TimelineRowID) -> Bool {
    TimelineRowMarkerRegistry.shared.markers(for: rowID).contains { marker in
      guard let window = marker.window else { return false }
      return abs(marker.convert(marker.bounds, to: window).minY - store.viewport.rulerY) < 1
    }
  }

  /// The top anchor from the row markers' frames (model geometry is enough for persistence).
  private func reportReadingAnchor() {
    let rulerY = Double(store.viewport.rulerY)
    let rows = TimelineRowMarkerRegistry.shared.allMarkers.compactMap { marker -> RowFrame? in
      guard let window = marker.window else { return nil }
      let frame = marker.convert(marker.bounds, to: window)
      return RowFrame(rowID: marker.rowID, minY: Double(frame.minY), height: Double(frame.height))
    }
    if let top = AnchorPicker.topAnchor(rows: rows, rulerY: rulerY) {
      store.readingAnchor = TimelineAnchor(rowID: top.frame.rowID, offset: CGFloat(top.offset))
    }
  }
}
