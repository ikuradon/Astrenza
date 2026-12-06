import SwiftUI
import TimelineSpikeKit

/// Variant `lazy` of the `.swiftUI` implementation (plan 4.5 b as written): `ScrollView` + `LazyVStack`
/// with `ScrollPosition`, `onScrollGeometryChange`
/// and `scrollTo(y:)` compensation after layout. Kept for the comparison in the spike report.
struct SwiftUILazyTimelineList: View {
  let store: TimelineStore
  /// `false`: rely on SwiftUI's own `scrollPosition` anchoring only (variant `lazyNative`).
  var compensates = true
  @State private var position = ScrollPosition(idType: TimelineRowID.self)
  @State private var tracker = LazyScrollTracker()

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(store.rows) { row in
          VStack(spacing: 0) {
            TimelineRowView(row: row)
            Divider()
          }
          .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(LazyScrollTracker.space))
          } action: { frame in
            rowMoved(row.id, frame: frame)
          }
        }
      }
      .scrollTargetLayout()
      .coordinateSpace(.named(LazyScrollTracker.space))
      .transaction { $0.disablesAnimations = true }
    }
    .scrollPosition($position, anchor: .top)
    .onScrollGeometryChange(for: ScrollGeometry.self) {
      $0
    } action: { _, geometry in
      tracker.offsetY = geometry.contentOffset.y + geometry.contentInsets.top
      tracker.visibleTop = tracker.offsetY
      tracker.visibleBottom = tracker.offsetY + geometry.containerSize.height - geometry.contentInsets.top
      if let anchor = tracker.anchor, let frame = tracker.frames[anchor.rowID],
        frame.maxY < tracker.visibleTop || frame.minY > tracker.visibleBottom
      {
        tracker.anchor = nil
        pickAnchor()
      }
    }
    .onScrollPhaseChange { _, phase in
      tracker.phase = phase
      if phase == .idle { reportReadingAnchor() }
    }
    .onChange(of: store.pendingRestore, initial: true) { _, anchor in
      guard let anchor else { return }
      restore(anchor)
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

  // MARK: Anchoring

  /// A row's content-space frame changed. When the held anchor moved in content space (layout above
  /// it changed), move the scroll offset by the same amount.
  private func rowMoved(_ id: TimelineRowID, frame: CGRect) {
    let previous = tracker.frames[id]
    tracker.frames[id] = frame
    guard let anchor = tracker.anchor, anchor.rowID == id, let previous else {
      if tracker.anchor == nil { pickAnchor() }
      return
    }
    let shift = frame.minY - previous.minY
    guard compensates, abs(shift) > 0.001 else { return }
    scroll(to: tracker.offsetY + shift)
  }

  private func scroll(to y: CGFloat) {
    tracker.offsetY = y
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { position.scrollTo(y: y) }
  }

  private func apply(_ batch: TimelineApplyBatch) {
    if !batch.scrollRequests.isEmpty {
      scroll(to: tracker.offsetY + batch.scrollDelta)
      for request in batch.scrollRequests { store.didApplyScroll(request.id) }
    }
  }

  /// Picks the top anchor from the known content frames.
  private func pickAnchor() {
    let top = tracker.visibleTop
    let candidates = tracker.frames.filter { $0.value.maxY > top }
    guard
      let best = candidates.min(by: { lhs, rhs in
        let left = lhs.value.minY >= top ? lhs.value.minY : -.infinity
        let right = rhs.value.minY >= top ? rhs.value.minY : -.infinity
        return left < right
      })
    else { return }
    tracker.anchor = TimelineAnchor(rowID: best.key, offset: best.value.minY - top)
  }

  private func reportReadingAnchor() {
    tracker.anchor = nil
    pickAnchor()
    if let anchor = tracker.anchor { store.readingAnchor = anchor }
  }

  private func restore(_ anchor: TimelineAnchor) {
    Task { @MainActor in
      var transaction = Transaction()
      transaction.disablesAnimations = true
      for _ in 0..<40 {
        withTransaction(transaction) { position.scrollTo(id: anchor.rowID, anchor: .top) }
        try? await Task.sleep(for: .milliseconds(50))
        if let frame = tracker.frames[anchor.rowID], abs(frame.minY - tracker.visibleTop) < 0.5 { break }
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
private final class LazyScrollTracker {
  nonisolated static let space = "timeline.content"
  var offsetY: CGFloat = 0
  var visibleTop: CGFloat = 0
  var visibleBottom: CGFloat = 0
  var frames: [TimelineRowID: CGRect] = [:]
  var anchor: TimelineAnchor?
  var phase = ScrollPhase.idle
  var observer: Int?
}
