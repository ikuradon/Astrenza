import SwiftUI
import TimelineSpikeKit

/// SwiftUI `List` implementation with `ScrollPosition` compensation.
///
/// `List` owns its row layout (lazy, estimated heights), so the only SwiftUI handles on the reading
/// position are `scrollPosition(id:)`-style row anchoring and `ScrollPosition.scrollTo(y:)`. The held
/// anchor's frame in the scroll view is observed per row (`onGeometryChange`); when it moves without a
/// scroll (a layout change), the offset is moved by the same amount. This corrects after the layout pass
/// that moved the row, which is the mechanism the spike measures.
struct SwiftUIListTimelineList: View {
  let store: TimelineStore
  @State private var position = ScrollPosition(idType: TimelineRowID.self)
  @State private var tracker = ListScrollTracker()

  var body: some View {
    ScrollViewReader { proxy in
      list(proxy)
    }
  }

  private func list(_ proxy: ScrollViewProxy) -> some View {
    List(store.rows) { row in
      TimelineRowView(row: row)
        .listRowInsets(EdgeInsets())
        .onGeometryChange(for: CGRect.self) { proxy in
          proxy.frame(in: .scrollView(axis: .vertical))
        } action: { frame in
          rowMoved(row.id, frame: frame)
        }
    }
    .listStyle(.plain)
    .transaction { $0.disablesAnimations = true }
    .scrollPosition($position, anchor: .top)
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      geometry.contentOffset.y + geometry.contentInsets.top
    } action: { _, offset in
      tracker.offsetY = offset
    }
    .onScrollPhaseChange { _, phase in
      tracker.phase = phase
      if phase == .idle {
        tracker.anchor = nil
        pickAnchor()
        if let anchor = tracker.anchor { store.readingAnchor = anchor }
      }
    }
    .onChange(of: store.pendingRestore, initial: true) { _, anchor in
      guard let anchor else { return }
      restore(anchor, proxy: proxy)
    }
    .onAppear {
      tracker.observer = store.addApplyObserver { batch in apply(batch) }
    }
    .onDisappear {
      if let token = tracker.observer { store.removeApplyObserver(token) }
      tracker.observer = nil
    }
    .accessibilityIdentifier("timeline.list")
  }

  /// `frame` is in the scroll view's visible coordinates (0 = the top of the visible region under the
  /// top inset). A move of the held anchor that no scroll explains is a layout change: scroll by it.
  private func rowMoved(_ id: TimelineRowID, frame: CGRect) {
    let previous = tracker.frames[id]
    tracker.frames[id] = (frame, tracker.offsetY)
    if tracker.anchor == nil { pickAnchor() }
    guard let anchor = tracker.anchor, anchor.rowID == id, let previous else { return }
    // Content y = visible y + offset; a change of content y is a layout shift.
    let shift = (frame.minY + tracker.offsetY) - (previous.frame.minY + previous.offset)
    guard abs(shift) > 0.001 else { return }
    scroll(to: tracker.offsetY + shift)
  }

  private func scroll(to y: CGFloat) {
    tracker.offsetY = y
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { position.scrollTo(y: y) }
  }

  private func apply(_ batch: TimelineApplyBatch) {
    guard !batch.scrollRequests.isEmpty else { return }
    scroll(to: tracker.offsetY + batch.scrollDelta)
    for request in batch.scrollRequests { store.didApplyScroll(request.id) }
  }

  private func pickAnchor() {
    let rows = tracker.frames.map { id, entry in
      RowFrame(
        rowID: id, minY: Double(entry.frame.minY + entry.offset - tracker.offsetY), height: Double(entry.frame.height))
    }
    guard let top = AnchorPicker.topAnchor(rows: rows, rulerY: 0) else { return }
    tracker.anchor = TimelineAnchor(rowID: top.frame.rowID, offset: CGFloat(top.offset))
  }

  private func restore(_ anchor: TimelineAnchor, proxy: ScrollViewProxy) {
    Task { @MainActor in
      var transaction = Transaction()
      transaction.disablesAnimations = true
      for _ in 0..<40 {
        withTransaction(transaction) { proxy.scrollTo(anchor.rowID, anchor: .top) }
        try? await Task.sleep(for: .milliseconds(50))
        if let entry = tracker.frames[anchor.rowID], abs(entry.frame.minY + entry.offset - tracker.offsetY) < 0.5 {
          break
        }
      }
      if anchor.offset != 0 { scroll(to: tracker.offsetY - anchor.offset) }
      tracker.anchor = anchor
      store.readingAnchor = anchor
      store.didRestore()
    }
  }
}

/// Scroll state the list tracks without re-rendering (not observed).
@MainActor
private final class ListScrollTracker {
  var offsetY: CGFloat = 0
  /// Last visible-space frame of each row and the offset it was measured at.
  var frames: [TimelineRowID: (frame: CGRect, offset: CGFloat)] = [:]
  var anchor: TimelineAnchor?
  var phase = ScrollPhase.idle
  var observer: Int?
}
