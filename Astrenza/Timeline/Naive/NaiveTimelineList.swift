import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// Negative control without any anchoring or offset compensation: `ScrollView` + `LazyVStack`, no
/// scroll-target layout (that would let SwiftUI anchor to a view). Expected to fail the anchor probe when
/// rows above the reading position grow or are inserted, and to pass when nothing changes height.
///
/// - Scripted scroll (`TimelineScrollRequest`): applied in the apply observer with
///   `ScrollPosition.scrollTo(y:)` relative to the offset tracked by `onScrollGeometryChange`.
/// - Restore requests are honoured only at row level (`ScrollViewReader.scrollTo(id, anchor: .top)`,
///   the offset is ignored, and the top of the timeline shows first): the wrong-content-first control
///   of the restore check.
/// - The reported reading anchor is the top anchor at the end of a scroll.
struct NaiveTimelineList: View {
  let store: TimelineStore
  @State private var position = ScrollPosition(y: 0)
  @State private var tracker = ScrollTracker()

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
      .scrollPosition($position)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        // `scrollTo(y:)` is measured from the top of the content, without the top inset.
        geometry.contentOffset.y + geometry.contentInsets.top
      } action: { _, offset in
        tracker.offsetY = offset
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
      .onAppear {
        tracker.observer = store.addApplyObserver { [tracker, store] batch in
          guard !batch.scrollRequests.isEmpty else { return }
          tracker.offsetY += batch.scrollDelta
          var transaction = Transaction()
          transaction.disablesAnimations = true
          withTransaction(transaction) { position.scrollTo(y: tracker.offsetY) }
          for request in batch.scrollRequests { store.didApplyScroll(request.id) }
        }
      }
      .onDisappear {
        if let token = tracker.observer { store.removeApplyObserver(token) }
        tracker.observer = nil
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
    if let top = AnchorPicker.topAnchor(rows: rows, rulerY: rulerY, bottomY: Double(store.viewport.maxY)) {
      store.readingAnchor = TimelineAnchor(rowID: top.frame.rowID, offset: CGFloat(top.offset))
    }
  }
}

/// Scroll offset the naive list tracks without re-rendering (not observed).
@MainActor
private final class ScrollTracker {
  var offsetY: CGFloat = 0
  var observer: Int?
}
